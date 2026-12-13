const base = Deno.env.get("SUPABASE_URL")!
const anon = Deno.env.get("SUPABASE_ANON_KEY")!
const admin = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!
const failure = (message: string, status: number) => Response.json({message}, {status})

Deno.serve(async req => {
  if (req.method !== "POST") return failure("POST required", 405)
  const url = new URL(req.url)
  const bucket = url.searchParams.get("bucket")
  const slug = url.searchParams.get("year") ?? ""
  const id = url.searchParams.get("id") ?? ""
  const avatar = bucket === "crawl-avatars"
  if ((!avatar && bucket !== "crawl-photos") || !/^\d{4}$/.test(slug) ||
      (!avatar && !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id))) return failure("Invalid upload", 400)
  const auth = {apikey: anon, Authorization: req.headers.get("Authorization") ?? "", "Content-Type":"application/json"}
  const member = await fetch(base + "/rest/v1/rpc/crawl_event", {method:"POST", headers: auth, body: JSON.stringify({op:"snapshot",body:{slug}})})
  if (!member.ok) return failure("Active event membership required", 403)
  const {event,me,profile} = await member.json()
  if (!me?.id || !profile?.id || !event?.id || (!avatar && event.status !== "live")) return failure("Event unavailable", 403)
  const limit = avatar ? 300000 : 3500000
  if (req.headers.get("content-type") !== "image/jpeg" || Number(req.headers.get("content-length")) > limit) return failure("Choose a smaller JPEG", 413)
  const reader = req.body?.getReader()
  if (!reader) return failure("Image required", 400)
  const parts: Uint8Array[] = []
  let size = 0
  for (;;) {
    const {done,value} = await reader.read()
    if (done) break
    size += value.length
    if (size > limit) { await reader.cancel(); return failure("Choose a smaller JPEG", 413) }
    parts.push(value)
  }
  const bytes = new Uint8Array(size)
  let offset = 0
  for (const part of parts) { bytes.set(part, offset); offset += part.length }
  if (bytes[0] !== 255 || bytes[1] !== 216 || bytes[2] !== 255) return failure("JPEG required", 400)
  const key = Deno.env.get("XMAS_MODERATION_KEY")
  const unavailable = () => failure("Photo screening is temporarily unavailable. Try again later.", 503)
  if (!key) return unavailable()
  try {
    let binary = ""
    for (let i=0; i<size; i+=8192) binary += String.fromCharCode(...bytes.subarray(i,i+8192))
    const scan = await fetch("https://api.openai.com/v1/moderations", {method:"POST",
      headers:{Authorization:"Bearer "+key,"Content-Type":"application/json"},
      body:JSON.stringify({model:"omni-moderation-latest",input:[{type:"image_url",image_url:{url:"data:image/jpeg;base64,"+btoa(binary)}}]})})
    if (!scan.ok) return unavailable()
    const flagged = (await scan.json()).results?.[0]?.flagged
    if (flagged === true) return failure("This image cannot be shared in the crawl.", 422)
    if (flagged !== false) return unavailable()
    const path = avatar ? profile.id+"/avatar.jpg" : event.id+"/"+me.id+"/"+id+".jpg"
    const saved = await fetch(base+"/storage/v1/object/"+bucket+"/"+path, {method:"POST",headers:{
      apikey:admin, Authorization:"Bearer "+admin, "Content-Type":"image/jpeg","x-upsert":String(avatar)}, body:bytes})
    if (!saved.ok) return failure("The photo could not be saved. Try again.", 503)
    return Response.json({ok:true})
  } catch { return unavailable() }
})
