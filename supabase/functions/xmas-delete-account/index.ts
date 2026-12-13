// Derive the account solely from the bearer token verified by Supabase Auth.
const base = Deno.env.get("SUPABASE_URL")!
const anon = Deno.env.get("SUPABASE_ANON_KEY")!
const admin = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
const adminHeaders = { apikey: admin, Authorization: `Bearer ${admin}`, "Content-Type": "application/json" }

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response(null, { status: 405 })
  const authorization = req.headers.get("Authorization") ?? ""
  const headers = { apikey: anon, Authorization: authorization, "Content-Type": "application/json" }
  const account = await fetch(`${base}/auth/v1/user`, { headers })
  if (!account.ok) return new Response(null, { status: 401 })
  const { id } = await account.json()
  if (typeof id !== "string" || !/^[a-f0-9-]{36}$/.test(id)) return new Response(null, { status: 401 })

  try {
    for (;;) {
      const result = await fetch(`${base}/rest/v1/rpc/xmas_my_uploads`, { method: "POST", headers, body: "{}" })
      if (!result.ok) throw Error()
      const files: { bucket: string, path: string }[] = await result.json()
      if (!files.length) break
      for (const bucket of new Set(files.map(f => f.bucket))) {
        if (!["crawl-photos", "crawl-avatars"].includes(bucket)) throw Error()
        const prefixes = files.filter(f => f.bucket === bucket).map(f => f.path)
        const removed = await fetch(`${base}/storage/v1/object/${bucket}`, {
          method: "DELETE", headers: adminHeaders, body: JSON.stringify({ prefixes })
        })
        if (!removed.ok) throw Error()
      }
    }
    const deleted = await fetch(`${base}/auth/v1/admin/users/${id}`, { method: "DELETE", headers: adminHeaders })
    if (!deleted.ok) throw Error()
    return Response.json({ ok: true })
  } catch {
    return Response.json({ message: "Deletion could not finish. Please try again." }, { status: 503 })
  }
})
