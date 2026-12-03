// Security rules tests for firestore.rules and storage.rules.
// Run from the firebase/ folder:
//   npm i -D firebase-tools @firebase/rules-unit-testing firebase
//   npx firebase emulators:exec --only firestore,storage --project demo-chorequest "node --test rules-tests/"
import { test, before, after, beforeEach } from 'node:test';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import {
  initializeTestEnvironment, assertSucceeds, assertFails,
} from '@firebase/rules-unit-testing';
import {
  doc, setDoc, getDoc, getDocs, updateDoc, deleteDoc, collection, collectionGroup,
  query, where, writeBatch, arrayRemove, serverTimestamp, deleteField, runTransaction,
} from 'firebase/firestore';
import { ref, uploadBytes, getBytes, deleteObject } from 'firebase/storage';

const dir = path.dirname(fileURLToPath(import.meta.url));
let env;

const F = 'famA';
const PARENT = 'parent1', PARENT2 = 'parent2', KID = 'kid1', KID2 = 'kid2', OUT = 'outsider', REMOVED = 'removedKid';

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-chorequest',
    firestore: { rules: readFileSync(path.join(dir, '..', 'firestore.rules'), 'utf8') },
    storage: { rules: readFileSync(path.join(dir, '..', 'storage.rules'), 'utf8') },
  });
});
after(async () => { await env?.cleanup(); });

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    // State as the Cloud Functions leave it after joins.
    await setDoc(doc(db, 'families', F), { name: 'A', ownerId: PARENT, members: [PARENT, PARENT2, KID, KID2], state: 'active' });
    await setDoc(doc(db, 'users', PARENT), { displayName: 'P', role: 'parent', familyId: F });
    await setDoc(doc(db, 'users', PARENT2), { displayName: 'P2', role: 'parent', familyId: F });
    await setDoc(doc(db, 'users', KID), { displayName: 'K', role: 'kid', familyId: F, stars: 5, lifetimeStars: 9, loginStreak: 1 });
    await setDoc(doc(db, 'users', KID2), { displayName: 'K2', role: 'kid', familyId: F, stars: 3 });
    await setDoc(doc(db, 'users', REMOVED), { displayName: 'R', role: 'kid', familyId: F, stars: 0 });
    await setDoc(doc(db, 'users', OUT), { displayName: 'O' });
    await setDoc(doc(db, 'families', F, 'chores', 'c1'), { name: 'Dishes' });
    await setDoc(doc(db, 'families', F, 'invites', 'i1'), { code: 'ABC123', role: 'parent', usedCount: 0 });
    await setDoc(doc(db, 'families', F, 'giftCardVault', 's1'), { kidId: KID, code: 'X', pin: '1' });
    await setDoc(doc(db, 'families', F, 'giftCardVault', 's2'), { kidId: KID2, code: 'Y', pin: '2' });
    await setDoc(doc(db, 'families', F, 'history', 'h1'), { type: 'choreCompleted', amount: 2 });
  });
});

const as = (uid) => env.authenticatedContext(uid).firestore();

// ---------- App flows that must keep working ----------

test('new user creates own profile', async () => {
  await assertSucceeds(setDoc(doc(as('newbie'), 'users', 'newbie'), { displayName: 'N', createdAt: serverTimestamp() }, { merge: true }));
});

test('start a family: create family, become parent, create wallet', async () => {
  await env.withSecurityRulesDisabled((c) => setDoc(doc(c.firestore(), 'users', 'founder'), { displayName: 'F' }));
  const db = as('founder');
  await assertSucceeds(setDoc(doc(db, 'families', 'famNew'), { name: 'New', ownerId: 'founder', members: ['founder'], state: 'active', createdAt: serverTimestamp(), ownerAttestation: { parentOrGuardianAdult: true, termsVersion: '2026-12-03', confirmedAt: serverTimestamp() } }));
  await assertSucceeds(setDoc(doc(db, 'users', 'founder'), { displayName: 'F', role: 'parent', familyId: 'famNew', lifetimeStars: deleteField() }, { merge: true }));
  await assertSucceeds(setDoc(doc(db, 'families', 'famNew', 'wallet', 'state'), { currencyCode: 'CAD', availableMinor: 0, updatedAt: serverTimestamp() }));
  await assertSucceeds(setDoc(doc(db, 'families', 'famNew', 'invites', 'inv'), { code: 'ZZZ999', role: 'kid', usedCount: 0 }));
});

test('kid re-saves profile after server join (stars 0) and on login streak', async () => {
  await assertSucceeds(setDoc(doc(as(KID), 'users', KID), { displayName: 'K', role: 'kid', familyId: F, stars: 0, lifetimeStars: 0 }, { merge: true }));
  await assertSucceeds(setDoc(doc(as(KID2), 'users', KID2), { displayName: 'K2', role: 'kid', familyId: F, stars: 3, loginStreak: 2 }, { merge: true }));
});

test('second parent re-saves the values the server set', async () => {
  await assertSucceeds(setDoc(doc(as(PARENT2), 'users', PARENT2), { displayName: 'P2', role: 'parent', familyId: F, lifetimeStars: deleteField() }, { merge: true }));
});

test('not-a-member reset clears own role/familyId', async () => {
  await assertSucceeds(setDoc(doc(as(KID), 'users', KID), { role: deleteField(), familyId: deleteField(), stars: 0 }, { merge: true }));
});

test('parent: family reads/writes, member query, invites, requests', async () => {
  const db = as(PARENT);
  await assertSucceeds(getDoc(doc(db, 'families', F)));
  await assertSucceeds(getDocs(query(collection(db, 'users'), where('familyId', '==', F))));
  await assertSucceeds(setDoc(doc(db, 'families', F, 'chores', 'c2'), { name: 'Bed' }));
  await assertSucceeds(getDocs(collection(db, 'families', F, 'invites')));
  await assertSucceeds(updateDoc(doc(db, 'families', F), { name: 'Renamed' }));
  await assertSucceeds(setDoc(doc(db, 'families', F, 'walletRequests', 'w1'), { requesterUid: PARENT, parentUid: PARENT, requestType: 'adjustment', amountMinor: -100, status: 'pending', createdAt: serverTimestamp() }));
  await assertSucceeds(setDoc(doc(db, 'families', F, 'submissionReviewRequests', 'r1'), { requesterUid: PARENT, submissionId: 's1', decision: 'approved', status: 'pending', createdAt: serverTimestamp() }));
  await assertSucceeds(getDoc(doc(db, 'families', F, 'giftCardVault', 's1')));
});

test('parent edits kid and removes a kid (saveKids batch)', async () => {
  const db = as(PARENT);
  await assertSucceeds(updateDoc(doc(db, 'users', KID), { displayName: 'Kiddo', colorHex: '#fff', stars: 7, updatedAt: serverTimestamp() }));
  const b = writeBatch(db);
  b.set(doc(db, 'families', F), { members: arrayRemove(KID2), updatedAt: serverTimestamp() }, { merge: true });
  b.set(doc(db, 'users', KID2), { stars: 0, updatedAt: serverTimestamp() }, { merge: true });
  await assertSucceeds(b.commit());
});

test('parent removes a kid in two steps (members batch, then detach) like saveKids', async () => {
  const db = as(PARENT);
  const b = writeBatch(db);
  b.set(doc(db, 'families', F), { members: arrayRemove(KID2), updatedAt: serverTimestamp() }, { merge: true });
  b.set(doc(db, 'users', KID2), { stars: 0, updatedAt: serverTimestamp() }, { merge: true });
  await assertSucceeds(b.commit());
  await assertSucceeds(setDoc(doc(db, 'users', KID2), { familyId: deleteField(), role: deleteField(), updatedAt: serverTimestamp() }, { merge: true }));
  // Detaching in the same batch as the members change is rejected (rules see the pre-batch members list).
  const b2 = writeBatch(db);
  b2.set(doc(db, 'families', F), { members: arrayRemove(KID), updatedAt: serverTimestamp() }, { merge: true });
  b2.set(doc(db, 'users', KID), { familyId: deleteField(), role: deleteField() }, { merge: true });
  await assertFails(b2.commit());
});

test('parent reverses a history entry (transaction on history + kid stars)', async () => {
  const db = as(PARENT);
  await assertSucceeds(runTransaction(db, async (t) => {
    const k = await t.get(doc(db, 'users', KID));
    t.update(doc(db, 'families', F, 'history', 'h1'), { reversed: true });
    t.update(doc(db, 'users', KID), { stars: k.data().stars - 2, updatedAt: serverTimestamp() });
  }));
});

test('kid: reads family data, submits, cancels, reads own gift card', async () => {
  const db = as(KID);
  await assertSucceeds(getDoc(doc(db, 'families', F)));
  await assertSucceeds(getDocs(collection(db, 'families', F, 'chores')));
  await assertSucceeds(setDoc(doc(db, 'families', F, 'submissions', 'sub1'), { type: 'choreCompleted', kidUid: KID, status: 'pending', familyId: F, rewardStars: 2, createdAt: new Date() }));
  await assertSucceeds(deleteDoc(doc(db, 'families', F, 'submissions', 'sub1')));
  await assertSucceeds(getDocs(query(collection(db, 'families', F, 'giftCardVault'), where('kidId', '==', KID))));
});

// ---------- Attacks that must be blocked ----------

test('outsider: self-set familyId grants no access', async () => {
  const db = as(OUT);
  await assertSucceeds(setDoc(doc(db, 'users', OUT), { role: 'kid', familyId: F }, { merge: true })); // harmless
  await assertFails(getDoc(doc(db, 'families', F)));
  await assertFails(getDocs(collection(db, 'families', F, 'chores')));
  await assertFails(getDocs(collection(db, 'families', F, 'giftCardVault')));
  await assertFails(getDoc(doc(db, 'users', KID)));
});

test('outsider cannot make themselves parent of a family they do not own', async () => {
  await assertFails(setDoc(doc(as(OUT), 'users', OUT), { role: 'parent', familyId: F }, { merge: true }));
  await assertFails(setDoc(doc(as('fresh'), 'users', 'fresh'), { displayName: 'x', role: 'parent', familyId: F }));
});

test('kid cannot promote self to parent', async () => {
  await assertFails(setDoc(doc(as(KID), 'users', KID), { role: 'parent' }, { merge: true }));
});

test('kid cannot raise own stars', async () => {
  await assertFails(setDoc(doc(as(KID), 'users', KID), { stars: 999 }, { merge: true }));
  await assertFails(setDoc(doc(as(KID), 'users', KID), { lifetimeStars: 999 }, { merge: true }));
  await assertFails(setDoc(doc(as('fresh2'), 'users', 'fresh2'), { displayName: 'x', stars: 50 }));
});

test('nobody but parents can read invites', async () => {
  await assertFails(getDocs(collectionGroup(as(OUT), 'invites')));
  await assertFails(getDocs(collection(as(KID), 'families', F, 'invites')));
  await assertFails(updateDoc(doc(as(OUT), 'families', F, 'invites', 'i1'), { usedCount: 1 }));
});

test('cannot create a family containing other people or owned by someone else', async () => {
  await assertFails(setDoc(doc(as(OUT), 'families', 'evil'), { name: 'e', ownerId: OUT, members: [OUT, KID], state: 'active' }));
  await assertFails(setDoc(doc(as(OUT), 'families', 'evil2'), { name: 'e', ownerId: PARENT, members: [OUT], state: 'active' }));
});

test('parent cannot change ownerId or the owner attestation', async () => {
  await assertFails(updateDoc(doc(as(PARENT2), 'families', F), { ownerId: PARENT2 }));
  await assertFails(updateDoc(doc(as(PARENT2), 'families', F), { ownerAttestation: { parentOrGuardianAdult: true, termsVersion: 'x', confirmedAt: serverTimestamp() } }));
});

test('family creation with a false or malformed attestation is rejected', async () => {
  const db = as('founder2');
  await assertFails(setDoc(doc(db, 'families', 'f2'), { name: 'n', ownerId: 'founder2', members: ['founder2'], state: 'active', ownerAttestation: { parentOrGuardianAdult: false, termsVersion: 'v', confirmedAt: serverTimestamp() } }));
  await assertFails(setDoc(doc(db, 'families', 'f3'), { name: 'n', ownerId: 'founder2', members: ['founder2'], state: 'active', ownerAttestation: { parentOrGuardianAdult: true, termsVersion: 'v', confirmedAt: new Date(2000, 1, 1) } }));
});

test('kid cannot create an already-approved submission or one for someone else', async () => {
  const db = as(KID);
  await assertFails(setDoc(doc(db, 'families', F, 'submissions', 'x1'), { kidUid: KID, status: 'approved', familyId: F }));
  await assertFails(setDoc(doc(db, 'families', F, 'submissions', 'x2'), { kidUid: KID, status: 'pending', reviewerUid: KID, familyId: F }));
  await assertFails(setDoc(doc(db, 'families', F, 'submissions', 'x3'), { kidUid: KID2, status: 'pending', familyId: F }));
});

test('gift card vault: no client writes, kids see only their own', async () => {
  await assertFails(setDoc(doc(as(PARENT), 'families', F, 'giftCardVault', 'new'), { kidId: KID, code: 'Z' }));
  await assertFails(getDoc(doc(as(KID), 'families', F, 'giftCardVault', 's2')));
});

test('kid cannot touch wallet or parent-only data', async () => {
  await assertFails(getDocs(collection(as(KID), 'families', F, 'walletLedger')));
  await assertFails(setDoc(doc(as(KID), 'families', F, 'chores', 'c9'), { name: 'none' }));
  await assertFails(updateDoc(doc(as(KID), 'users', KID2), { stars: 100 }));
});

test('removed kid (not in members) loses access', async () => {
  await assertFails(getDocs(collection(as(REMOVED), 'families', F, 'chores')));
});

test('parent can detach a removed kid, but not a current member', async () => {
  await assertSucceeds(setDoc(doc(as(PARENT), 'users', REMOVED), { role: deleteField(), familyId: deleteField(), stars: 0 }, { merge: true }));
  await assertFails(setDoc(doc(as(PARENT), 'users', KID), { role: deleteField(), familyId: deleteField() }, { merge: true }));
});

test('positive wallet adjustment is rejected', async () => {
  await assertFails(setDoc(doc(as(PARENT), 'families', F, 'walletRequests', 'w2'), { requesterUid: PARENT, parentUid: PARENT, requestType: 'adjustment', amountMinor: 500, status: 'pending', createdAt: serverTimestamp() }));
});

// ---------- Storage ----------

const photo = new Uint8Array([0xff, 0xd8, 0xff, 0xe0]);
const pathFor = (fid) => `families/${fid}/submissions/sub1/evidence-sub1.jpg`;

test('storage: family member can upload, read and delete chore photos', async () => {
  const s = env.authenticatedContext(KID).storage();
  await assertSucceeds(uploadBytes(ref(s, pathFor(F)), photo, { contentType: 'image/jpeg' }));
  await assertSucceeds(getBytes(ref(env.authenticatedContext(PARENT).storage(), pathFor(F))));
  await assertSucceeds(deleteObject(ref(env.authenticatedContext(PARENT).storage(), pathFor(F))));
});

test('storage: outsiders, signed-out users, other paths and non-images are blocked', async () => {
  await env.withSecurityRulesDisabled((c) => uploadBytes(ref(c.storage(), pathFor(F)), photo, { contentType: 'image/jpeg' }));
  await assertFails(getBytes(ref(env.authenticatedContext(OUT).storage(), pathFor(F))));
  await assertFails(getBytes(ref(env.unauthenticatedContext().storage(), pathFor(F))));
  await assertFails(deleteObject(ref(env.authenticatedContext(OUT).storage(), pathFor(F))));
  await assertFails(uploadBytes(ref(env.authenticatedContext(OUT).storage(), 'anything/file.bin'), photo));
  await assertFails(uploadBytes(ref(env.authenticatedContext(KID).storage(), `families/${F}/submissions/s2/x.html`), photo, { contentType: 'text/html' }));
});
