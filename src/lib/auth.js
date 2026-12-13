// The only place the browser talks to the auth provider (today Supabase Auth / GoTrue through
// supabase-js). Thin pass-throughs with the same arguments and { data, error } results, so a
// future provider swap touches this file only. Screens import from here, never `supabase.auth`.
import { supabase } from "../supabase.js";

const auth = () => supabase.auth;

export const getSession = () => auth().getSession();
export const refreshSession = () => auth().refreshSession();
export const onAuthStateChange = (cb) => auth().onAuthStateChange(cb);
export const signInWithPassword = (credentials) => auth().signInWithPassword(credentials);
export const signUp = (credentials) => auth().signUp(credentials);
export const signOut = (options) => auth().signOut(options);
export const resetPasswordForEmail = (email, options) => auth().resetPasswordForEmail(email, options);
export const updateUser = (attributes) => auth().updateUser(attributes);

/** two-step verification (TOTP) */
export const mfa = {
  getAuthenticatorAssuranceLevel: () => auth().mfa.getAuthenticatorAssuranceLevel(),
  listFactors: () => auth().mfa.listFactors(),
  enroll: (params) => auth().mfa.enroll(params),
  unenroll: (params) => auth().mfa.unenroll(params),
  challengeAndVerify: (params) => auth().mfa.challengeAndVerify(params),
};
