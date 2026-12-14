// /api/v1 and every /api/v1/* path rewritten by vercel.json → the catch-all handler
export { default } from "./[...path].js";
