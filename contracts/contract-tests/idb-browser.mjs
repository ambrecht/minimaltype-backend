/** Real-browser integration probe. Compile adapter TS first; no product origin/DB.
 * Usage: PLAYWRIGHT_MODULE=/absolute/path/playwright/index.mjs ADAPTER_JS=/tmp/adapter-js
 *        CHROMIUM_EXECUTABLE=/path/to/chromium node contracts/contract-tests/idb-browser.mjs chromium
 * The caller may use the existing Playwright WebKit installation via PLAYWRIGHT_BROWSERS_PATH.
 */
import http from "node:http";
import { readFile, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { resolve, join, relative } from "node:path";
import { pathToFileURL } from "node:url";
import { randomUUID } from "node:crypto";

const engine = process.argv[2] ?? "chromium";
if (!["chromium", "webkit"].includes(engine)) throw Error("unsupported_engine");
const modulePath = process.env.PLAYWRIGHT_MODULE;
const jsDirectory = process.env.ADAPTER_JS;
if (!modulePath || !jsDirectory)
  throw Error("provide locked Playwright module and compiled adapter");
const playwright = await import(pathToFileURL(modulePath).href);
const root = resolve(jsDirectory);
const profile = await mkdtemp(join(tmpdir(), "mt-cloud-browser-"));
const databaseName = "minimaltype-cloud-lab-" + randomUUID();
const fixture = async (name) =>
  JSON.parse(await readFile(new URL("../fixtures/" + name + ".json", import.meta.url)));
const fixtures = {
  mapping: await fixture("mapping"),
  pending: await fixture("archive-request"),
  receipt: await fixture("archive-receipt"),
  original: await fixture("session"),
};

// Optional HTTP vertical slice: a test-only server-held synthetic bearer from
// the guarded PostgreSQL lab. Never a deployable BFF or a credential in IDB.
const labGrant = process.env.MT_F03_LAB_GRANT
  ? JSON.parse(await readFile(process.env.MT_F03_LAB_GRANT, "utf8"))
  : null;
if (
  labGrant !== null &&
  (!Number.isInteger(labGrant.port) ||
    labGrant.port < 1024 ||
    labGrant.port > 65535 ||
    !/^[0-9a-f-]{36}$/.test(labGrant.accountId) ||
    !/^[A-Za-z0-9_-]{64}$/.test(labGrant.accessToken))
)
  throw Error("invalid_synthetic_grant");

async function forwardLabRequest(req, res, parsed) {
  if (labGrant === null) throw Error("disabled_lab_bridge");
  const path = parsed.pathname.slice("/lab-api".length);
  const post = req.method === "POST" && path === "/sessions" && parsed.search === "";
  const get =
    req.method === "GET" &&
    (path === "/account" ||
      path === "/sync/pull" ||
      path === "/sync/snapshot" ||
      /^\/sessions\/[0-9a-f-]{36}$/.test(path));
  if (
    (!post && !get) ||
    req.headers.host !== new URL(url).host ||
    (post && req.headers.origin !== url)
  )
    throw Error("invalid_lab_bridge_request");
  let body = Buffer.alloc(0);
  for await (const chunk of req) {
    if (body.length + chunk.length > 65536) throw Error("lab_body_limit");
    body = Buffer.concat([body, chunk]);
  }
  const headers = {
    Host: "minimaltype-backend.invalid",
    Authorization: "Bearer " + labGrant.accessToken,
    "X-Expected-Account": labGrant.accountId,
  };
  if (post) {
    if (!/^[0-9a-f-]{36}$/.test(req.headers["idempotency-key"] ?? ""))
      throw Error("invalid_operation");
    headers["Content-Type"] = "application/json";
    headers["Idempotency-Key"] = req.headers["idempotency-key"];
    headers["Content-Length"] = body.length;
  }
  await new Promise((resolve, reject) => {
    const upstream = http.request(
      {
        hostname: "127.0.0.1",
        port: labGrant.port,
        path: "/api/v1" + path + parsed.search,
        method: req.method,
        headers,
        timeout: 8000,
      },
      (response) => {
        res.writeHead(response.statusCode, {
          "Content-Type": response.headers["content-type"] ?? "application/json",
          "Cache-Control": "no-store",
        });
        response.pipe(res);
        response.on("end", resolve);
        response.on("error", reject);
      },
    );
    upstream.on("error", reject);
    upstream.on("timeout", () => upstream.destroy(Error("lab_timeout")));
    upstream.end(post ? body : undefined);
  });
}

const server = http.createServer(async (req, res) => {
  try {
    if (req.url === "/") {
      res.writeHead(200, { "Content-Type": "text/html", "Cache-Control": "no-store" });
      res.end("<!doctype html><meta charset=utf-8><title>Cloud adapter IDB lab</title>");
      return;
    }
    const parsed = new URL(req.url, "http://127.0.0.1");
    const pathname = parsed.pathname;
    if (pathname.startsWith("/lab-api/")) {
      await forwardLabRequest(req, res, parsed);
      return;
    }
    const target = resolve(root, "." + pathname);
    if (relative(root, target).startsWith("..") || !pathname.endsWith(".js"))
      throw Error("invalid_path");
    const bytes = await readFile(target);
    res.writeHead(200, { "Content-Type": "text/javascript", "Cache-Control": "no-store" });
    res.end(bytes);
  } catch {
    res.writeHead(404);
    res.end();
  }
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
const url = "http://127.0.0.1:" + server.address().port;
const options = {
  headless: true,
  ...(engine === "chromium"
    ? {
        args: ["--no-sandbox", "--disable-dev-shm-usage"],
        ...(process.env.CHROMIUM_EXECUTABLE
          ? { executablePath: process.env.CHROMIUM_EXECUTABLE }
          : {}),
      }
    : {}),
};
let context;
try {
  context = await playwright[engine].launchPersistentContext(profile, options);
  console.log("Browser:", engine, context.browser()?.version() ?? "persistent context");
  let page = context.pages()[0] ?? (await context.newPage());
  await page.goto(url);
  const lease = await page.evaluate(
    async ({ databaseName, fixtures }) => {
      const a = await import("/indexeddb.js");
      const db = await a.openCloudAdapterLab(databaseName);
      const { mapping, pending, receipt, original } = fixtures;
      const owner = mapping.accountId;
      const check = (v, message) => {
        if (!v) throw Error(message);
      };
      const rejects = async (work, code) => {
        try {
          await work();
        } catch (e) {
          if (!String(e).includes(code)) throw e;
          return;
        }
        throw Error("expected rejection: " + code);
      };
      const lease = await a.selectCloudAccount(db, owner);
      // Independent local archive fixture (not the same Cloud DB or object store).
      const localOpen = indexedDB.open(databaseName + "-local-original-fixture", 1);
      localOpen.onupgradeneeded = () => localOpen.result.createObjectStore("originals");
      const local = await new Promise((resolve, reject) => {
        localOpen.onsuccess = () => resolve(localOpen.result);
        localOpen.onerror = reject;
      });
      const commit = local.transaction("originals", "readwrite");
      commit.objectStore("originals").put(pending.text, mapping.localId);
      await new Promise((resolve, reject) => {
        commit.oncomplete = resolve;
        commit.onabort = reject;
      });
      local.close();
      await a.enqueueArchivedSession(db, lease, mapping, pending);
      await a.enqueueArchivedSession(db, lease, mapping, pending);
      check((await a.pendingArchives(db, lease)).length === 1, "idempotent outbox");
      await rejects(
        () => a.enqueueArchivedSession(db, lease, mapping, { ...pending, text: "changed" }),
        "operation_conflict",
      );
      await rejects(
        () => a.enqueueArchivedSession(db, lease, { ...mapping, localId: 99 }, pending),
        "mapping_conflict",
      );
      await rejects(
        () =>
          a.acknowledgeArchivedSession(db, lease, pending.operationId, receipt, {
            ...original,
            text: "corrupt",
          }),
        "original_mismatch",
      );
      check((await a.pendingArchives(db, lease)).length === 1, "bad ACK retired pending");
      await a.acknowledgeArchivedSession(db, lease, pending.operationId, receipt, original);
      check((await a.pendingArchives(db, lease)).length === 0, "verified ACK missing");
      // A second queued entry must survive sign-out and process restart.
      const queued = {
        ...pending,
        sessionId: crypto.randomUUID(),
        operationId: crypto.randomUUID(),
        text: "later synthetic original",
      };
      await a.enqueueArchivedSession(
        db,
        lease,
        { ...mapping, localId: 43, cloudId: queued.sessionId },
        queued,
      );
      const other = await a.selectCloudAccount(db, "00000000-0000-4000-8000-000000000001");
      check((await a.pendingArchives(db, other)).length === 0, "cross-account outbox leak");
      await rejects(() => a.pendingArchives(db, lease), "account_changed");
      await a.selectCloudAccount(db, null);
      const renewed = await a.selectCloudAccount(db, owner);
      check((await a.pendingArchives(db, renewed)).length === 1, "logout lost pending");
      const epoch = "00000000-0000-4000-8000-000000000010";
      const snapshotId = "00000000-0000-4000-8000-000000000011";
      const session = (n) => ({
        ...original,
        sessionId: "00000000-0000-4000-8000-" + String(n).padStart(12, "0"),
      });
      await a.stageSnapshotPage(db, renewed, null, {
        accountId: owner,
        epoch,
        snapshotId,
        highWater: "4",
        nextPage: "page-two",
        resumeCursor: null,
        sessions: [session(1), session(2)],
      });
      check(
        (await a.currentCursor(db, renewed)) === null,
        "cursor advanced before complete snapshot",
      );
      check((await a.cloudSessions(db, renewed)).length === 0, "partial snapshot visible");
      check((await a.recoveryPosition(db, renewed)).count === 2, "staging position");
      db.close();
      return renewed;
    },
    { databaseName, fixtures },
  );
  console.log(
    "PASS durable idempotent outbox, verified receipt + GET, account isolation, first staged page",
  );

  // Full persistent-browser context restart: disk-backed IndexedDB, not a mock.
  await context.close();
  context = await playwright[engine].launchPersistentContext(profile, options);
  page = context.pages()[0] ?? (await context.newPage());
  await page.goto(url);
  await page.evaluate(
    async ({ databaseName, fixtures, lease }) => {
      const a = await import("/indexeddb.js");
      const db = await a.openCloudAdapterLab(databaseName);
      const { mapping, original, pending } = fixtures;
      const owner = mapping.accountId;
      const check = (v, message) => {
        if (!v) throw Error(message);
      };
      const rejects = async (work, code) => {
        try {
          await work();
        } catch (e) {
          if (!String(e).includes(code)) throw e;
          return;
        }
        throw Error("expected rejection: " + code);
      };
      const get = async (store, key) =>
        new Promise((resolve, reject) => {
          const request = db.transaction(store).objectStore(store).get(key);
          request.onsuccess = () => resolve(request.result);
          request.onerror = reject;
        });
      const mutate = async (store, action) => {
        const tx = db.transaction(store, "readwrite");
        action(tx.objectStore(store));
        await new Promise((resolve, reject) => {
          tx.oncomplete = resolve;
          tx.onabort = reject;
        });
      };
      const session = (n) => ({
        ...original,
        sessionId: "00000000-0000-4000-8000-" + String(n).padStart(12, "0"),
      });
      check((await a.pendingArchives(db, lease)).length === 1, "outbox missing after restart");
      const progress = await a.recoveryPosition(db, lease);
      check(
        progress.count === 2 && progress.nextPage === "page-two",
        "staging missing after restart",
      );
      const staging = await get("staging", owner);
      const generation = staging.generation;
      const final = {
        accountId: owner,
        epoch: progress.epoch,
        snapshotId: progress.snapshotId,
        highWater: "4",
        nextPage: null,
        resumeCursor: "resume-four",
        sessions: [session(3), session(4)],
      };
      // True IDB transaction abort: first add succeeds, second conflicts on its primary key.
      await mutate("records", (store) => store.add({ ...session(4), generation }));
      await rejects(() => a.stageSnapshotPage(db, lease, "page-two", final), "indexeddb_");
      check(
        (await get("records", [owner, generation, session(3).sessionId])) === undefined,
        "partial snapshot commit",
      );
      check(
        (await a.recoveryPosition(db, lease)).count === 2 &&
          (await a.currentCursor(db, lease)) === null,
        "transaction abort advanced staging/cursor",
      );
      await mutate("records", (store) => store.delete([owner, generation, session(4).sessionId]));
      await a.stageSnapshotPage(db, lease, "page-two", final);
      check(
        (await a.cloudSessions(db, lease)).length === 4 &&
          (await a.currentCursor(db, lease)).sequence === "4",
        "atomic completed generation",
      );
      check(
        (await a.cloudSessions(db, lease)).every((item) => item.text === original.text),
        "exact Unicode/NUL",
      );
      const delta = {
        accountId: owner,
        epoch: progress.epoch,
        afterSequence: "4",
        highWater: "6",
        nextCursor: "six",
        hasMore: false,
        changes: [5, 6].map((n) => ({
          sequence: String(n),
          kind: "archived",
          sessionId: session(n).sessionId,
          revisionId: null,
          resourceRevision: "1",
        })),
      };
      const fetchRecord = async (id) => ({ ...original, sessionId: id });
      await rejects(
        () =>
          a.applyArchiveDelta(db, lease, delta, async (id) =>
            id === session(6).sessionId
              ? { ...original, sessionId: id, text: "wrong" }
              : fetchRecord(id),
          ),
        "original_mismatch",
      );
      check((await a.currentCursor(db, lease)).sequence === "4", "bad original advanced cursor");
      // Actual rollback after first record put: intentionally corrupt a managed cache fixture only.
      await mutate("records", (store) =>
        store.put({ ...session(6), generation, text: "conflict" }),
      );
      await rejects(() => a.applyArchiveDelta(db, lease, delta, fetchRecord), "original_conflict");
      check(
        (await get("records", [owner, generation, session(5).sessionId])) === undefined,
        "partial delta write",
      );
      check((await a.currentCursor(db, lease)).sequence === "4", "delta cursor advanced on abort");
      await mutate("records", (store) => store.delete([owner, generation, session(6).sessionId]));
      await a.applyArchiveDelta(db, lease, delta, fetchRecord);
      check(
        (await a.cloudSessions(db, lease)).length === 6 &&
          (await a.currentCursor(db, lease)).sequence === "6",
        "delta durable merge",
      );

      // Delayed network reply after explicit account switch must not commit.
      let release, started;
      const wait = new Promise((resolve) => {
        release = resolve;
      });
      const ready = new Promise((resolve) => {
        started = resolve;
      });
      const lateDelta = {
        ...delta,
        afterSequence: "6",
        highWater: "7",
        nextCursor: "seven",
        changes: [{ ...delta.changes[0], sequence: "7", sessionId: session(7).sessionId }],
      };
      const inFlight = a.applyArchiveDelta(db, lease, lateDelta, async (id) => {
        started();
        await wait;
        return fetchRecord(id);
      });
      await ready;
      const foreign = await a.selectCloudAccount(db, "00000000-0000-4000-8000-000000000002");
      release();
      await rejects(() => inFlight, "account_changed");
      check((await a.cloudSessions(db, foreign)).length === 0, "foreign cache exposure");
      const active = await a.selectCloudAccount(db, owner);
      check((await a.currentCursor(db, active)).sequence === "6", "late delta committed");

      // A new recovery stays separate until the atomic pointer flip.
      const replacement = {
        ...final,
        snapshotId: "00000000-0000-4000-8000-000000000022",
        highWater: "7",
        nextPage: "replace-two",
        resumeCursor: null,
        sessions: [session(1)],
      };
      await a.stageSnapshotPage(db, active, null, replacement);
      check(
        (await a.cloudSessions(db, active)).length === 6,
        "old active cloud data hidden prematurely",
      );
      await a.abandonSnapshot(db, active);
      check(await a.pruneRetiredCloudCache(db, active), "abandoned staging cleanup");
      check((await a.cloudSessions(db, active)).length === 6, "cleanup removed active data");
      check(
        (await a.pendingArchives(db, active)).length === 1,
        "cleanup removed independent pending entry",
      );

      // Source replacement activates the fresh generation with its final cursor,
      // then boundedly prunes only the old managed cache.
      await a.stageSnapshotPage(db, active, null, replacement);
      await a.stageSnapshotPage(db, active, "replace-two", {
        ...replacement,
        nextPage: null,
        resumeCursor: "replace-complete",
        sessions: [session(2)],
      });
      check(
        (await a.currentCursor(db, active)).sequence === "7" &&
          (await a.cloudSessions(db, active)).length === 2,
        "replacement pointer/cursor not atomic",
      );
      check(await a.pruneRetiredCloudCache(db, active), "superseded generation cleanup");
      check(
        (await a.pendingArchives(db, active)).length === 1,
        "replacement lost pending original",
      );

      // Three independently stored large originals must remain page-readable
      // without materializing the full managed cache into a JS array.
      const large = await a.openCloudAdapterLab("minimaltype-cloud-lab-" + crypto.randomUUID());
      const largeLease = await a.selectCloudAccount(large, owner);
      const largeText = "界".repeat(2_000_000);
      const digest = Array.from(
        new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(largeText))),
        (byte) => byte.toString(16).padStart(2, "0"),
      ).join("");
      const largeSession = (n) => ({ ...session(n), text: largeText, textSha256: digest });
      const largePage = {
        accountId: owner,
        epoch: progress.epoch,
        snapshotId: "00000000-0000-4000-8000-000000000033",
        highWater: "3",
        nextPage: "large-next",
        resumeCursor: null,
        sessions: [largeSession(31), largeSession(32)],
      };
      await a.stageSnapshotPage(large, largeLease, null, largePage);
      await a.stageSnapshotPage(large, largeLease, "large-next", {
        ...largePage,
        nextPage: null,
        resumeCursor: "large-done",
        sessions: [largeSession(33)],
      });
      const bounded = await a.cloudSessions(large, largeLease);
      check(bounded.length === 2, "managed archive read byte cap");
      const remaining = await a.cloudSessions(large, largeLease, bounded[1].sessionId);
      check(
        remaining.length === 1 && remaining[0].text === largeText,
        "managed archive pagination lost original",
      );
      large.close();

      const localOpen = indexedDB.open(databaseName + "-local-original-fixture", 1);
      const local = await new Promise((resolve, reject) => {
        localOpen.onsuccess = () => resolve(localOpen.result);
        localOpen.onerror = reject;
      });
      const lookup = local.transaction("originals").objectStore("originals").get(mapping.localId);
      const retained = await new Promise((resolve, reject) => {
        lookup.onsuccess = () => resolve(lookup.result);
        lookup.onerror = reject;
      });
      check(retained === pending.text, "local archive altered");
      local.close();
      db.close();
    },
    { databaseName, fixtures, lease },
  );
  console.log(
    "PASS actual process restart, snapshot and delta transaction rollback, exact bytes, stale account reply, local original preserved",
  );
  if (labGrant !== null) {
    await page.evaluate(async () => {
      const adapter = await import("/indexeddb.js");
      const api = async (path, options) => {
        const response = await fetch("/lab-api/" + path, options);
        if (!response.ok) throw Error("actual HTTP status " + response.status);
        return response.json();
      };
      const account = await api("account");
      const owner = account.accountId;
      if (!account.entitlements.includes("cloud_sync")) throw Error("actual explicit entitlement");
      const db = await adapter.openCloudAdapterLab("minimaltype-cloud-lab-" + crypto.randomUUID());
      const lease = await adapter.selectCloudAccount(db, owner);
      const lineage = crypto.randomUUID();
      const localOpen = indexedDB.open(
        "minimaltype-local-original-fixture-" + crypto.randomUUID(),
        1,
      );
      localOpen.onupgradeneeded = () => localOpen.result.createObjectStore("originals");
      const localArchive = await new Promise((resolve, reject) => {
        localOpen.onsuccess = () => resolve(localOpen.result);
        localOpen.onerror = reject;
      });
      const upload = async (localId, text) => {
        const save = localArchive.transaction("originals", "readwrite");
        save.objectStore("originals").put(text, localId);
        await new Promise((resolve, reject) => {
          save.oncomplete = resolve;
          save.onabort = reject;
        });
        const pending = {
          schemaVersion: 1,
          sessionId: crypto.randomUUID(),
          operationId: crypto.randomUUID(),
          text,
          startedAt: null,
          completedAt: new Date().toISOString(),
        };
        const mapping = {
          accountId: owner,
          archiveLineageId: lineage,
          localId,
          cloudId: pending.sessionId,
        };
        await adapter.enqueueArchivedSession(db, lease, mapping, pending);
        const receipt = await api("sessions", {
          method: "POST",
          headers: { "Content-Type": "application/json", "Idempotency-Key": pending.operationId },
          body: JSON.stringify(pending),
        });
        // Repeat exact POST, as after lost response, before independent original read.
        const replay = await api("sessions", {
          method: "POST",
          headers: { "Content-Type": "application/json", "Idempotency-Key": pending.operationId },
          body: JSON.stringify(pending),
        });
        if (JSON.stringify(receipt) !== JSON.stringify(replay))
          throw Error("actual HTTP receipt replay");
        const original = await api("sessions/" + pending.sessionId);
        await adapter.acknowledgeArchivedSession(db, lease, pending.operationId, replay, original);
        return pending;
      };
      const first = await upload(1, "  Berlin.\r\nPersisch عشق A\u0308 🪶 \x00  ");
      const snapshot = await api("sync/snapshot");
      await adapter.stageSnapshotPage(db, lease, null, snapshot);
      const before = await adapter.currentCursor(db, lease);
      if (
        before.sequence !== "1" ||
        (await adapter.cloudSessions(db, lease))[0].text !== first.text
      ) {
        throw Error("actual server snapshot");
      }
      const second = await upload(2, "Ein zweiter unabhängiger Schreibakt.");
      const delta = await api("sync/pull?limit=4&cursor=" + encodeURIComponent(before.cursor));
      await adapter.applyArchiveDelta(db, lease, delta, (id) => api("sessions/" + id));
      const recovered = await adapter.cloudSessions(db, lease);
      if (
        (await adapter.currentCursor(db, lease)).sequence !== "2" ||
        recovered.length !== 2 ||
        !recovered.some(
          (item) => item.sessionId === second.sessionId && item.text === second.text,
        ) ||
        (await adapter.pendingArchives(db, lease)).length !== 0
      )
        throw Error("actual durable delta");
      // A new local database models another device with no cached data.
      const device = await adapter.openCloudAdapterLab(
        "minimaltype-cloud-lab-" + crypto.randomUUID(),
      );
      const otherLease = await adapter.selectCloudAccount(device, owner);
      const complete = await api("sync/snapshot");
      await adapter.stageSnapshotPage(device, otherLease, null, complete);
      if (
        (await adapter.currentCursor(device, otherLease)).sequence !== "2" ||
        (await adapter.cloudSessions(device, otherLease)).length !== 2
      )
        throw Error("new device recovery");
      device.close();
      const retained = localArchive.transaction("originals").objectStore("originals").get(1);
      const saved = await new Promise((resolve, reject) => {
        retained.onsuccess = () => resolve(retained.result);
        retained.onerror = reject;
      });
      if (saved !== first.text) throw Error("cloud operation overwrote local archive");
      localArchive.close();
      db.close();
    });
    console.log(
      "PASS actual Haskell/PostgreSQL HTTP -> browser IndexedDB: idempotent POST, independent GET, snapshot, delta, new device",
    );
  }
  await context.setOffline(true);
  await page.evaluate(
    async ({ databaseName, fixtures }) => {
      const a = await import("/indexeddb.js"); // already-loaded module, no request
      const db = await a.openCloudAdapterLab(databaseName);
      const lease = await a.selectCloudAccount(db, fixtures.mapping.accountId);
      const pending = {
        ...fixtures.pending,
        sessionId: crypto.randomUUID(),
        operationId: crypto.randomUUID(),
      };
      await a.enqueueArchivedSession(
        db,
        lease,
        { ...fixtures.mapping, localId: 44, cloudId: pending.sessionId },
        pending,
      );
      if ((await a.pendingArchives(db, lease)).length !== 2) throw Error("offline queue failed");
      db.close();
    },
    { databaseName, fixtures },
  );
  console.log("PASS offline enqueue without network");
} finally {
  if (context) await context.close();
  await new Promise((resolve) => server.close(resolve));
  await rm(profile, { recursive: true, force: true });
}
