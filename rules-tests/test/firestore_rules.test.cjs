const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { after, before, beforeEach, test } = require("node:test");
const {
  assertFails,
  assertSucceeds,
  initializeTestEnvironment,
} = require("@firebase/rules-unit-testing");
const {
  collection,
  deleteDoc,
  doc,
  getDoc,
  getDocs,
  setDoc,
} = require("firebase/firestore");

const projectId = "demo-jeevandhara";
let testEnv;

before(async () => {
  testEnv = await initializeTestEnvironment({
    projectId,
    firestore: {
      rules: fs.readFileSync(
        path.join(__dirname, "..", "..", "firestore.rules"),
        "utf8",
      ),
    },
  });
});

after(async () => {
  await testEnv?.cleanup();
});

beforeEach(async () => {
  await testEnv.clearFirestore();
  await testEnv.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    await setDoc(doc(db, "users/alice"), { name: "Alice" });
    await setDoc(doc(db, "users/bob"), { name: "Bob" });
    await setDoc(doc(db, "users/alice/fields/field_001"), { name: "North" });
    await setDoc(doc(db, "users/alice/fields/field_001/npk/latest"), {
      nitrogenRaw: 120,
    });
    await setDoc(doc(db, "users/alice/fields/field_001/private/data"), {
      secret: true,
    });
    await setDoc(doc(db, "users/bob/fields/field_002"), { name: "South" });
    await setDoc(doc(db, "iotDevices/device_001"), { owner: "alice" });
  });
});

test("authenticated users can read and update only their own profile", async () => {
  const db = testEnv.authenticatedContext("alice").firestore();

  await assertSucceeds(getDoc(doc(db, "users/alice")));
  await assertSucceeds(setDoc(doc(db, "users/alice"), { name: "A" }, { merge: true }));
  await assertFails(getDoc(doc(db, "users/bob")));
  await assertFails(setDoc(doc(db, "users/bob"), { name: "Changed" }));
});

test("users can list their fields and read only their own latest NPK reading", async () => {
  const db = testEnv.authenticatedContext("alice").firestore();

  await assertSucceeds(getDocs(collection(db, "users/alice/fields")));
  await assertSucceeds(
    getDoc(doc(db, "users/alice/fields/field_001")),
  );
  await assertSucceeds(
    getDoc(doc(db, "users/alice/fields/field_001/npk/latest")),
  );
  await assertFails(getDoc(doc(db, "users/bob/fields/field_002")));
  await assertFails(
    getDoc(doc(db, "users/bob/fields/field_002/npk/latest")),
  );
});

test("field documents and sensor readings are client read-only", async () => {
  const db = testEnv.authenticatedContext("alice").firestore();

  await assertFails(
    setDoc(doc(db, "users/alice/fields/field_001"), { name: "Changed" }),
  );
  await assertFails(
    setDoc(doc(db, "users/alice/fields/field_001/npk/latest"), {
      nitrogenRaw: 999,
    }),
  );
  await assertFails(
    deleteDoc(doc(db, "users/alice/fields/field_001/npk/latest")),
  );
  await testEnv.withSecurityRulesDisabled(async (context) => {
    await deleteDoc(
      doc(context.firestore(), "users/alice/fields/field_001/npk/latest"),
    );
  });
  await assertFails(
    setDoc(doc(db, "users/alice/fields/field_001/npk/latest"), {
      nitrogenRaw: 999,
    }),
  );
  await assertFails(
    getDoc(doc(db, "users/alice/fields/field_001/private/data")),
  );
});

test("unauthenticated users and clients cannot access iotDevices", async () => {
  const unauthenticatedDb = testEnv.unauthenticatedContext().firestore();
  const authenticatedDb = testEnv.authenticatedContext("alice").firestore();

  await assertFails(getDoc(doc(unauthenticatedDb, "users/alice")));
  await assertFails(getDoc(doc(authenticatedDb, "iotDevices/device_001")));
  await assertFails(
    setDoc(doc(authenticatedDb, "iotDevices/device_001"), { owner: "alice" }),
  );
});
