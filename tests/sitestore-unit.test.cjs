// Сақтау қабатының бірлік тесттері (желісіз): айырма, timeout, қайталау, логта құпия жоқ
"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const { createSiteStore, diff } = require("../lib/sitestore");

const base = () => ({ owner: { name: "A" }, users: [{ id: "aa000001", nick: "a" }, { id: "aa000002", nick: "b" }],
  orders: [{ id: "o1" }], giveaways: [{ id: "g1" }], spinReceipts: { "aa000001:rq": { i: 1 } }, sessions: { "h:1": { uid: "aa000001", exp: 1 } }, wheelCost: 1 });

test("diff: тек өзгерген жолдар, жаңа жазба басында, өшіру тек рұқсат етілгенде", () => {
  const b = base(), a = structuredClone(b);
  a.users[1].nick = "B"; a.orders.unshift({ id: "o2" }); a.giveaways = []; delete a.sessions["h:1"]; a.sessions["h:2"] = { uid: "aa000002", exp: 2 };
  a.spinReceipts["aa000002:rq"] = { i: 2 }; a.wheelCost = 2; delete a.owner; a.newKey = true;
  const revs = { users: { aa000002: 3 }, orders: { o1: 1 }, giveaways: { g1: 4 }, settings: { wheelCost: 2, owner: 1 } };
  const d = diff(b, a, revs);
  assert.deepEqual(d.users, [{ id: "aa000002", rev: 3, doc: { id: "aa000002", nick: "B" } }]);
  assert.deepEqual(d.orders, [{ id: "o2", rev: 0, doc: { id: "o2" } }]);
  assert.deepEqual(d.giveaways, [{ id: "g1", rev: 4, doc: null }]);
  assert.deepEqual(d.sessions, [{ key: "h:2", doc: { uid: "aa000002", exp: 2 } }, { key: "h:1", doc: null }]);
  assert.deepEqual(d.spin_receipts, [{ key: "aa000002:rq", doc: { i: 2 } }]);
  assert.deepEqual(d.settings.sort((x, y) => x.key.localeCompare(y.key)),
    [{ key: "newKey", rev: 0, value: true }, { key: "owner", rev: 1, value: null, delete: true }, { key: "wheelCost", rev: 2, value: 2 }]);
  assert.deepEqual(diff(b, structuredClone(b), revs), {}, "өзгеріс жоқ → бос");
  const del = structuredClone(b); del.users.pop();
  assert.throws(() => diff(b, del, revs), /user_delete_not_supported/);
  const tail = structuredClone(b); tail.orders.push({ id: "o9" });
  assert.throws(() => diff(b, tail, revs), /orders_order_not_supported/, "жаңа жазба соңында болса реті сақталмайды → тоқтайды");
});

test("commit: жауапсыз RPC → timeout, сол commit_id-мен қайталанады, 503, логта кілт/дерек жоқ", async () => {
  const ids = [], logs = [];
  const supabase = { rpc: (name, args) => { ids.push(args.p_commit_id); return new Promise(() => {}); } };
  const store = createSiteStore({ supabase, log: { error: m => logs.push(m) }, retries: 3, retryDelayMs: 1, timeoutMs: 20 });
  const b = base(), a = structuredClone(b); a.users[0].nick = "secret-nick-value";
  await assert.rejects(store.commit(b, a), e => e.status === 503 && e.code === "storage_failed");
  assert.equal(ids.length, 3); assert.equal(new Set(ids).size, 1, "барлық қайталау бір commit_id");
  assert.equal(store.isStale(), true, "келесі жазудан бұрын қайта жүктеледі");
  assert.ok(logs.length === 1 && !logs[0].includes("secret-nick-value"), "логта дерек мазмұны жоқ");
});

test("commit: Postgres қатесі қайталанбайды; 40001 → 409 және қайта жүктеу; сәтті жауап revision жаңартады", async () => {
  let calls = 0, reply;
  const supabase = { rpc: async () => { calls++; return reply; } };
  const store = createSiteStore({ supabase, log: { error() {} }, retryDelayMs: 1 });
  const b = base(), a = structuredClone(b); a.users[0].nick = "x";
  reply = { data: null, error: { code: "40001", message: "conflict" } };
  await assert.rejects(store.commit(b, a), e => e.status === 409 && e.code === "conflict_retry");
  assert.equal(calls, 1); assert.equal(store.isStale(), true);
  reply = { data: null, error: { code: "23514", message: "check" } }; calls = 0;
  await assert.rejects(store.commit(b, a), e => e.status === 400); assert.equal(calls, 1);
  reply = { data: { status: "applied", revs: { users: { aa000001: 7 }, orders: {}, giveaways: {}, settings: {} } }, error: null };
  await store.commit(b, a);
  assert.equal(store.revisions().users.aa000001, 7);
});
