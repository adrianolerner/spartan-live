import assert from "node:assert/strict";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import test from "node:test";

const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), "spartan-sec-"));
process.env.VIEWER_USER = "spartan";
process.env.SESSION_SECRET = "teste-sessao-sec";
process.env.MTX_USER = "site";
process.env.MTX_PASSWORD = "leitura";
process.env.MTX_AUTH_SECRET = "segredo-motor-sec";
process.env.MTX_API_URL = "http://127.0.0.1:1";
process.env.MTX_HLS_URL = "http://127.0.0.1:1";
process.env.DATA_DIR = dataDir;

const { ROLE_ADMIN, createUser, emptyStore, saveUsers, setUserPassword } = await import("./users.mjs");
const store = emptyStore();
createUser(store, "spartan", { role: ROLE_ADMIN, now: 1 });
setUserPassword(store, "spartan", "senha-do-admin", 2);
createUser(store, "ana", { now: 3 });
setUserPassword(store, "ana", "senha-da-ana", 4);
saveUsers(path.join(dataDir, "users.json"), store);

const { onRequest } = await import("./server.mjs");

function listen() {
  const server = http.createServer(onRequest);
  return new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(server)));
}

function ask(server, { method = "POST", target = "/", headers = {}, body = "" } = {}) {
  const { port } = server.address();
  return new Promise((resolve, reject) => {
    const req = http.request({
      hostname: "127.0.0.1",
      port,
      method,
      path: target,
      headers: {
        "content-type": "application/json",
        "content-length": Buffer.byteLength(body),
        ...headers,
      },
    }, (res) => {
      const chunks = [];
      res.on("data", (chunk) => chunks.push(chunk));
      res.on("end", () => {
        const raw = Buffer.concat(chunks).toString("utf8");
        let json = null;
        try { json = JSON.parse(raw); } catch { /* não-json */ }
        resolve({ status: res.statusCode, headers: res.headers, raw, json });
      });
    });
    req.on("error", reject);
    req.end(body);
  });
}

test("/api/mtx-auth recusa chamadas encaminhadas por proxy (X-Forwarded-For)", async () => {
  const server = await listen();
  try {
    const proxied = await ask(server, {
      target: "/api/mtx-auth?secret=segredo-motor-sec",
      headers: { "x-forwarded-for": "203.0.113.50" },
      body: JSON.stringify({ action: "read", user: "site", password: "leitura" }),
    });
    assert.equal(proxied.status, 403);
  } finally {
    server.close();
  }
});

test("/api/mtx-auth isola rate-limit por body.ip e não derruba outros IPs nem leitura interna", async () => {
  const server = await listen();
  try {
    for (let i = 0; i < 20; i += 1) {
      const bad = await ask(server, {
        target: "/api/mtx-auth?secret=segredo-motor-sec",
        body: JSON.stringify({
          action: "publish",
          ip: "203.0.113.10",
          path: "ana",
          user: "ana",
          password: "senha-errada",
        }),
      });
      assert.equal(bad.status, 401);
    }

    const blocked = await ask(server, {
      target: "/api/mtx-auth?secret=segredo-motor-sec",
      body: JSON.stringify({
        action: "publish",
        ip: "203.0.113.10",
        path: "ana",
        user: "ana",
        password: "senha-da-ana",
      }),
    });
    assert.equal(blocked.status, 429, "IP atacante bloqueado após 20 falhas");

    const otherPublisher = await ask(server, {
      target: "/api/mtx-auth?secret=segredo-motor-sec",
      body: JSON.stringify({
        action: "publish",
        ip: "198.51.100.5",
        path: "ana",
        user: "ana",
        password: "senha-da-ana",
      }),
    });
    assert.equal(otherPublisher.status, 200, "outro IP legítimo continua publicando");

    const internalRead = await ask(server, {
      target: "/api/mtx-auth?secret=segredo-motor-sec",
      body: JSON.stringify({ action: "read", user: "site", password: "leitura" }),
    });
    assert.equal(internalRead.status, 200, "leitura interna do site nunca é bloqueada");

    const internalApi = await ask(server, {
      target: "/api/mtx-auth?secret=segredo-motor-sec",
      body: JSON.stringify({ action: "api", user: "site", password: "leitura" }),
    });
    assert.equal(internalApi.status, 200, "API interna do site nunca é bloqueada");
  } finally {
    server.close();
  }
});

test("rotas de credencial do publisher aplicam bloqueio após 8 tentativas inválidas", async () => {
  const server = await listen();
  try {
    const routes = [
      { target: "/api/viewers", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
      { target: "/api/share", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
      { target: "/api/switch", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
      { target: "/api/claim", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
      { target: "/api/stop", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
      {
        target: "/api/thumb",
        headers: {
          "x-spartan-user": "ana",
          "x-spartan-password": "errada",
          "x-spartan-name": "ana",
        },
        body: "",
      },
      { target: "/api/viewers", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
      { target: "/api/share", body: JSON.stringify({ name: "ana", user: "ana", password: "errada" }) },
    ];

    for (const item of routes) {
      const reply = await ask(server, {
        target: item.target,
        headers: { "x-forwarded-for": "198.51.100.77", ...(item.headers || {}) },
        body: item.body,
      });
      assert.equal(reply.status, 401, `${item.target} deve responder 401`);
    }

    const blocked = await ask(server, {
      target: "/api/viewers",
      headers: { "x-forwarded-for": "198.51.100.77" },
      body: JSON.stringify({ name: "ana", user: "ana", password: "senha-da-ana" }),
    });
    assert.equal(blocked.status, 429, "9a tentativa do mesmo IP deve ser bloqueada com 429");
  } finally {
    server.close();
  }
});
