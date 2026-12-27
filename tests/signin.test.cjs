const test=require("node:test");
const assert=require("node:assert/strict");
const crypto=require("node:crypto");
test("OIDC verifies issuer, audience, browser binding and single use",async t=>{
 const {SignJWT,exportJWK}=await import("jose");
 const {privateKey,publicKey}=crypto.generateKeyPairSync("rsa",{modulusLength:2048});
 const key=await exportJWK(publicKey);
 const env={AUTH_ORIGIN:"https://local.example",TELEGRAM_CLIENT_ID:"12345",TELEGRAM_CLIENT_SECRET:crypto.randomUUID(),GOOGLE_CLIENT_ID:"test-google",GOOGLE_CLIENT_SECRET:crypto.randomUUID(),APPLE_CLIENT_ID:"test-apple",APPLE_CLIENT_SECRET:crypto.randomUUID()};
 const old={...process.env};
 Object.assign(process.env,env);
 t.after(()=>{for(const k of Object.keys(env)) if(old[k]===undefined)delete process.env[k];else process.env[k]=old[k]});
 const auth=require("../lib/signin");
 let jwt;
 t.mock.method(global,"fetch",async url=>String(url).endsWith("/token")?Response.json({id_token:jwt}):Response.json({keys:[key]}));
 for(const [site,issuer] of Object.entries({telegram:"https://oauth.telegram.org",google:"https://accounts.google.com",apple:"https://appleid.apple.com"})){
  for(const valid of [false,true]){
   const req={method:"GET",headers:{}};
   const headers={};
   const res={setHeader:(k,v)=>headers[k]=v,writeHead:(_,h)=>Object.assign(headers,h),end(){}};
   const url=new URL("/auth/"+site+"/start",env.AUTH_ORIGIN);
   await auth.handle(req,res,url);
   const params=new URL(headers.Location).searchParams;
   req.headers.cookie=headers["Set-Cookie"].split(";")[0];
   jwt=await new SignJWT({id:1234,nonce:params.get("nonce")}).setSubject("user").setProtectedHeader({alg:"RS256"}).setIssuer(issuer).setAudience(valid?params.get("client_id"):"other").setIssuedAt().setExpirationTime("1m").sign(privateKey);
   const callback=new URL(params.get("redirect_uri"));
   callback.searchParams.set("state",params.get("state"));
   callback.searchParams.set("code","local-test");
   await auth.handle(req,res,callback);
   if(!valid){assert.equal(headers.Location,"/#me/error");continue}
   assert.match(headers.Location,/^\/#me\/login\//);
   const ticket=headers.Location.split("/").pop();
   assert.throws(()=>auth.consume({headers:{}},ticket));
   const identity=auth.consume(req,ticket);
   assert.equal(identity.name,site);
   assert.equal(identity.telegramId,site==="telegram"?"1234":"");
   assert.throws(()=>auth.consume(req,ticket));
  }
 }
});
