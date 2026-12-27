// Authorization code flow. No provider tokens or site sessions in redirects.
const crypto = require("node:crypto");
const flows = new Map();
const random = () => crypto.randomBytes(32).toString("base64url");
const digest = value => crypto.createHash("sha256").update(value).digest("base64url");
const providers = new Map();
const origin = process.env.AUTH_ORIGIN || "";
function add(name, issuer, auth, token, keys) {
  const id = process.env[name.toUpperCase()+"_CLIENT_ID"];
  const secret = process.env[name.toUpperCase()+"_CLIENT_SECRET"];
  if (id && secret && /^https:\/\/[^/?#]+$/.test(origin))
    providers.set(name,{id,secret,issuer,auth,token,keys});
}
add("telegram","https://oauth.telegram.org","https://oauth.telegram.org/auth","https://oauth.telegram.org/token","https://oauth.telegram.org/.well-known/jwks.json");
add("google","https://accounts.google.com","https://accounts.google.com/o/oauth2/v2/auth","https://oauth2.googleapis.com/token","https://www.googleapis.com/oauth2/v3/certs");
add("apple","https://appleid.apple.com","https://appleid.apple.com/auth/authorize","https://appleid.apple.com/auth/token","https://appleid.apple.com/auth/keys");

function readFlow(req, state, phase) {
  const f=flows.get(state);
  if(!f || f.until<Date.now() || f.phase!==phase ||
    !(req.headers.cookie||"").split(/;\s*/).includes("__Host-a782="+f.browser)) throw Error();
  flows.delete(state);
  return f;
}
async function handle(req,res,url) {
  res.setHeader("Cache-Control","no-store");
  res.setHeader("Referrer-Policy","no-referrer");
  const redirect=location=>{res.writeHead(303,{Location:location});res.end()};
  try {
    if (url.pathname==="/auth/providers") {
      res.setHeader("Content-Type","application/json");
      return res.end(JSON.stringify([...providers.keys()]));
    }
    const [, ,name,action]=url.pathname.split("/");
    const p=providers.get(name);
    if(!p) throw Error();
    const redirect_uri=origin+"/auth/"+name+"/callback";
    if(action==="start" && req.method==="GET"){
      for(const [k,v] of flows) if(v.until<Date.now()) flows.delete(k);
      if(flows.size>=4096) throw Error();
      const state=random(),browser=random(),verifier=random(),nonce=random();
      flows.set(state,{phase:"start",name,browser,verifier,nonce,until:Date.now()+300000});
      res.setHeader("Set-Cookie","__Host-a782="+browser+"; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=360");
      const params=new URLSearchParams({client_id:p.id,redirect_uri,response_type:"code",state});
      if(name!=="apple"){
        params.set("scope","openid profile");
        params.set("code_challenge",digest(verifier));
        params.set("code_challenge_method","S256");
      }
      if(name!=="telegram") params.set("nonce",nonce);
      return redirect(p.auth+"?"+params);
    }
    if(action!=="callback" || req.method!=="GET") throw Error();
    const f=readFlow(req,url.searchParams.get("state"),"start");
    const code=url.searchParams.get("code");
    if(name!==f.name || !code) throw Error();
    const headers={};
    const body=new URLSearchParams({grant_type:"authorization_code",code,client_id:p.id,redirect_uri});
    if(name!=="apple") body.set("code_verifier",f.verifier);
    if(name==="telegram") headers.Authorization="Basic "+Buffer.from(p.id+":"+p.secret).toString("base64");
    else body.set("client_secret",p.secret);
    const response=await fetch(p.token,{method:"POST",headers,body,redirect:"error",signal:AbortSignal.timeout(8000)});
    if(!response.ok) throw Error();
    const {jwtVerify,createRemoteJWKSet}=await import("jose");
    p.jwks ||= createRemoteJWKSet(new URL(p.keys));
    const {payload}=await jwtVerify((await response.json()).id_token,p.jwks,{
      issuer:p.issuer,audience:p.id,algorithms:["RS256","ES256","EdDSA"],requiredClaims:["sub","iat","exp"],maxTokenAge:"5m"
    });
    if(!payload.sub || (name!=="telegram" && payload.nonce!==f.nonce)) throw Error();
    if(name==="telegram" && !/^[1-9]\d{0,15}$/.test(String(payload.id))) throw Error();
    const ticket=random();
    flows.set(ticket,{phase:"finish",browser:f.browser,until:Date.now()+60000,
      identity:{name,subject:digest(name+":"+payload.sub),telegramId:name==="telegram"?String(payload.id):"",
        username:payload.preferred_username,display:payload.name}});
    redirect("/#me/login/"+ticket);
  }catch{redirect("/#me/error")}
}
module.exports={handle,consume:(req,ticket)=>readFlow(req,ticket,"finish").identity};
