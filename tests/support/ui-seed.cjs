// Тек жергілікті Preview-ге арналған тест деректері: localhost:5781 + a782_ui_dev базасы (мекенжай өзгертілмейді).
// Іске қосу: алдымен ui-dev.cjs (базаны нөлден құрады), содан кейін node tests/support/ui-seed.cjs — бір рет.
// winter-cup: 8 гильдия торда (4 жоспарланған матч) + «Kok Bori» — қабылданған, бірақ торға қойылмаған резерв
// (сервер ауыстыруға тек турнирге қабылданған гильдияны рұқсат етеді). Silk Road, Aral Wave, Tengri Five тіркелмеген.
"use strict";
const pg=require("./pg-supabase.cjs");
(async()=>{
const B="http://localhost:5781";
const j=(m,u,b,h={})=>fetch(B+u,{method:m,headers:{"Content-Type":"application/json",...h},body:b?JSON.stringify(b):undefined}).then(async r=>({s:r.status,b:await r.json().catch(()=>null)}));
const own=(await j("POST","/api/telegram/login",{identifier:"x",key:"IBX-"+"C".repeat(32)})).b.token;
const adm=(await j("POST","/api/admin/login",{pin:"123456"},{Authorization:"Bearer "+own})).b.token;
const H={Authorization:"Bearer "+own,"x-admin-token":adm};
// IBX кілті бір реттік: Owner сессиясы керек болса, UI_SEED_SESSION=<уақытша файл> беріледі (репозиторийге жазылмайды)
if(process.env.UI_SEED_SESSION)require("fs").writeFileSync(process.env.UI_SEED_SESSION,JSON.stringify({token:own,admin:adm}),{mode:0o600});
const names=["Nomad Esports","Steppe Wolves","Altyn Orda","Qazaq Legion","Sky Raiders","Turan Clan","Ural Storm","Batyr Squad","Kok Bori","Silk Road","Aral Wave","Tengri Five"];
for(let i=0;i<names.length;i++)await j("POST","/api/admin/guilds",{slug:names[i].toLowerCase().replace(/ /g,"-"),name:names[i],game:"Free Fire",leaderTelegramId:1000+i,leaderName:"Leader "+(i+1)},H);
const q=pg.sqlFor("a782_ui_dev");
const r=q("insert into public.rating_events (guild_id,kind,points,reason,game) select id,'manual_adjustment', (array[540,410,365,220,150,90,80,70,60,50,40,30])[rn], 'UI preview seed', game from (select id, game, row_number() over (order by created_at) rn from public.guilds) g");
const ids=(await j("GET","/api/games/free-fire/guilds")).b;
const list=(ids.guilds||ids.list||ids).slice?((ids.guilds||ids.list||ids)):[];
const g=list.slice(0,8).map(x=>x.id);
const tid=(await j("POST","/api/admin/tournaments",{slug:"winter-cup",title:"A782 Winter Cup",game:"free-fire",startsAt:"2031-03-01T10:00:00Z",maxGuilds:9},H)).b.id;
const reserve=list.find(x=>x.slug==="kok-bori").id;
await j("POST",`/api/admin/tournaments/${tid}/status`,{status:"registration"},H);
for(const id of [...g,reserve])await j("POST",`/api/admin/tournaments/${tid}/guilds`,{guildId:id},H);
await j("POST",`/api/admin/tournaments/${tid}/status`,{status:"ongoing"},H);
const bk=await j("POST",`/api/admin/tournaments/${tid}/bracket`,{guilds:g,firstAt:"2031-03-01T12:00:00Z",gapMinutes:30},H);
// Профиль preview: мүшелер, deputy, аяқталған турнир + нәтиже + құрам, гильдия тарихы
const t2=(await j("POST","/api/admin/tournaments",{slug:"autumn-cup",title:"A782 Autumn Cup",game:"free-fire",startsAt:"2026-10-01T10:00:00Z",maxGuilds:4},H)).b.id;
await j("POST",`/api/admin/tournaments/${t2}/status`,{status:"registration"},H);
for(const id of g.slice(0,4))await j("POST",`/api/admin/tournaments/${t2}/guilds`,{guildId:id},H);
await j("POST",`/api/admin/tournaments/${t2}/status`,{status:"ongoing"},H);
const rs=await j("POST",`/api/admin/tournaments/${t2}/results`,{results:g.slice(0,4).map((id,i)=>({guildId:id,place:i+1}))},H);
const fin=await j("POST",`/api/admin/tournaments/${t2}/status`,{status:"finished"},H);
const nicks=["Arman_FF","Dana","Yerlan.","Aisha","Timur","Saule"];
const q2=s=>{const x=q(s);if(x.error)console.log("SQL",x.error.message.slice(0,160));return x};
q2(`with a as (insert into public.accounts (telegram_id, display_name) select 5000+i, (array['${nicks.join("','")}'])[i] from generate_series(1,6) i returning id, telegram_id)
 insert into public.guild_members (guild_id, game, account_id, role, joined_at)
 select g.id, g.game, a.id, case when a.telegram_id=5001 then 'deputy' else 'member' end, now() - (a.telegram_id-5000)*interval '9 days'
 from a, public.guilds g where g.slug='nomad-esports'`);
// Тарих: Timur бұрын Steppe Wolves-та болған
q2(`insert into public.guild_members (guild_id, game, account_id, role, joined_at, left_at)
 select g.id, g.game, a.id, 'member', now()-interval '120 days', now()-interval '50 days' from public.accounts a, public.guilds g where a.telegram_id=5005 and g.slug='steppe-wolves'`);
q2(`insert into public.tournament_roster (registration_id, tournament_id, guild_id, account_id, slot)
 select r.id, r.tournament_id, r.guild_id, m.account_id, case when row_number() over (order by m.joined_at) > 4 then 'substitute' else 'main' end
 from public.tournament_registrations r join public.tournaments t on t.id=r.tournament_id and t.slug in ('autumn-cup','winter-cup')
 join public.guild_members m on m.guild_id=r.guild_id and m.left_at is null
 join public.guilds g on g.id=r.guild_id and g.slug='nomad-esports' where r.status='approved'`);
// Атақтар (басшы қояды) + сайт профилі толтырылған ойыншы
q2(`update public.guild_members m set title = t.title from (values (5001,'Капитан'),(5002,'Снайпер'),(5003,'Медик')) t(tg,title), public.accounts a
 where a.id = m.account_id and a.telegram_id = t.tg and m.left_at is null`);
q2(`update public.guild_members m set title = 'Құрушы' from public.guilds g where g.id = m.guild_id and g.slug = 'nomad-esports' and m.role = 'leader'`);
const pa=(await j("POST","/api/telegram/login",{identifier:"x",key:"IBX-"+"A".repeat(32)})).b.token;
await j("PUT","/api/me",{nick:"Bek_FF",bio:"Rush-ойыншы. Кешкі турнирлерге дайынмын.",ff:"1189 4421 07",mc:"BekCraft",tg:"@ibutux"},{Authorization:"Bearer "+pa});
await j("GET","/api/guilds/mine",null,{Authorization:"Bearer "+pa}); // аккаунт жасалады
q2(`insert into public.guild_members (guild_id, game, account_id, role, title) select g.id, g.game, a.id, 'member', 'Rusher' from public.accounts a, public.guilds g where a.telegram_id=111 and g.slug='nomad-esports'`);
console.log(r.error?r.error.message:"seeded", "guilds",g.length,"bracket",bk.s,"results",rs.s,"finish",fin.s);
if(bk.s!==200||g.includes(reserve)){console.error("seed сәтсіз");process.exit(1)}
})();
