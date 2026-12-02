import { NextResponse } from "next/server";
import { createSupabaseServerClient } from "@/lib/supabase/server";

/**
 * Both AI routes spend money on every call. They were reachable by anyone who
 * knew the URL, so this gates them behind a real session and caps how fast a
 * single account can call them.
 *
 * The counter lives in memory, which means it is per server instance: good
 * enough to stop a loop from one browser, not a substitute for a shared limiter
 * (Upstash, Supabase, or a platform rule) once this runs on more than one node.
 */
const WINDOW_MS = 60_000;
const MAX_REQUESTS_PER_WINDOW = 15;

const hits = new Map<string, { count: number; resetAt: number }>();

function rateLimit(userId: string) {
  const now = Date.now();
  const entry = hits.get(userId);

  if (!entry || entry.resetAt <= now) {
    hits.set(userId, { count: 1, resetAt: now + WINDOW_MS });
    return { allowed: true, retryAfterSeconds: 0 };
  }

  entry.count += 1;

  if (entry.count > MAX_REQUESTS_PER_WINDOW) {
    return { allowed: false, retryAfterSeconds: Math.ceil((entry.resetAt - now) / 1000) };
  }

  return { allowed: true, retryAfterSeconds: 0 };
}

// Entries are tiny, but an unbounded map is still a leak on a long-lived node.
function sweep() {
  const now = Date.now();
  hits.forEach((entry, key) => {
    if (entry.resetAt <= now) hits.delete(key);
  });
}

export type GuardResult = { userId: string; response?: never } | { userId?: never; response: NextResponse };

/** Returns the caller's id, or the response to send back instead. */
export async function guardAiRoute(): Promise<GuardResult> {
  const supabase = await createSupabaseServerClient();

  // With Supabase unconfigured the app runs in its local-only mode; the routes
  // then serve their mock answers and there is nobody to attribute calls to.
  if (!supabase) return { userId: "anonymous-local" };

  const { data } = await supabase.auth.getClaims();
  const userId = typeof data?.claims?.sub === "string" ? data.claims.sub : null;

  if (!userId) {
    return {
      response: NextResponse.json({ error: "Sign in to use this feature." }, { status: 401 })
    };
  }

  if (hits.size > 500) sweep();

  const { allowed, retryAfterSeconds } = rateLimit(userId);

  if (!allowed) {
    return {
      response: NextResponse.json(
        { error: "Too many requests. Please wait a moment and try again." },
        { status: 429, headers: { "Retry-After": String(retryAfterSeconds) } }
      )
    };
  }

  return { userId };
}
