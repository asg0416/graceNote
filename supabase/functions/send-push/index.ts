import "jsr:@supabase/functions-js/edge-runtime.d.ts";

// The old generic endpoint let callers supply arbitrary recipients and text.
// Notification delivery now flows only through DB events and scheduled jobs.
Deno.serve(() =>
  new Response(JSON.stringify({ error: "This endpoint has been retired" }), {
    status: 410,
    headers: { "Content-Type": "application/json" },
  })
);
