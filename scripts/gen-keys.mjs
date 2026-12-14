#!/usr/bin/env node
// Secrets for a self-hosted install (docker compose / Cloud Run). Prints .env lines to stdout:
//   node scripts/gen-keys.mjs >> .env                      # everything new
//   JWT_SECRET=… node scripts/gen-keys.mjs --keys-only     # anon/service keys again from an existing secret
// The anon and service-role keys are HS256 JWTs signed with JWT_SECRET, the secret GoTrue signs
// user sessions with and PostgREST verifies them with. Keep the output out of git.
// ZATCA_ENCRYPTION_KEY encrypts the companies' ZATCA private keys — back it up: losing it means
// onboarding every company with ZATCA again.
import crypto from "node:crypto";
import { signJwt } from "../api/_jwt.js";

const args = new Set(process.argv.slice(2));
const years = Number(process.env.KEY_YEARS || 10);
const rand = (n) => crypto.randomBytes(n).toString("base64url");

const secret = process.env.JWT_SECRET || rand(48);
if (secret.length < 32) { console.error("JWT_SECRET must be at least 32 characters"); process.exit(1); }
const iat = Math.floor(Date.now() / 1000);
const exp = iat + Math.round(years * 365.25 * 86400);
const key = (role) => signJwt({ role, iss: "supabase", iat, exp }, secret);

const out = [];
if (!process.env.JWT_SECRET) out.push(`JWT_SECRET=${secret}`);
out.push(`ANON_KEY=${key("anon")}`, `SERVICE_ROLE_KEY=${key("service_role")}`);
if (!args.has("--keys-only")) {
  out.push(`POSTGRES_PASSWORD=${crypto.randomBytes(24).toString("hex")}`,
           `CRON_SECRET=${rand(32)}`,
           `ZATCA_ENCRYPTION_KEY=${crypto.randomBytes(32).toString("base64")}`);
}
console.log(`# generated ${new Date().toISOString()} by scripts/gen-keys.mjs — keys valid ${years} years\n${out.join("\n")}`);
