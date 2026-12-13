type Job = {
  job_id: string
  token: string
  environment: 'production' | 'development'
  kind: 'next_stop' | 'announcement'
  title: string
}

const env = (name: string) => Deno.env.get(name) || ''
const utf8 = new TextEncoder()

function createTokenSigner() {
  const secret = env('APNS_PRIVATE_KEY').replaceAll('\\n','\n')
  const pem = secret.replace(/-----[^-]+-----/g,'').replace(/\s/g,'')
  const input = Uint8Array.from(atob(pem), c => c.charCodeAt(0))
  return crypto.subtle.importKey('pkcs8',input,{name:'ECDSA',namedCurve:'P-256'},false,['sign'])
}
function base64url(value: Uint8Array) {
  return btoa(String.fromCharCode(...value)).replaceAll('+','-').replaceAll('/','_').replaceAll('=','')
}
async function apnsJWT() {
  const head = base64url(utf8.encode(JSON.stringify({alg:'ES256',kid:env('APNS_KEY_ID')})))
  const body = base64url(utf8.encode(JSON.stringify({iss:env('APNS_TEAM_ID'),iat:Math.floor(Date.now()/1000)})))
  const payload = head + '.' + body
  const signer = await createTokenSigner()
  const signature = await crypto.subtle.sign({name:'ECDSA',hash:'SHA-256'},signer,utf8.encode(payload))
  return payload + '.' + base64url(new Uint8Array(signature))
}
async function secretMatches(input: string, expected: string) {
  const digest = async (value: string) => new Uint8Array(await crypto.subtle.digest('SHA-256',utf8.encode(value)))
  const [a,b] = await Promise.all([digest(input),digest(expected)])
  return a.reduce((diff, byte, index) => diff | (byte ^ b[index]), 0) === 0
}
async function rpc<T>(op: string, body: Record<string,unknown> = {}) {
  const token = env('SUPABASE_SERVICE_ROLE_KEY')
  const result = await fetch(env('SUPABASE_URL')+'/rest/v1/rpc/crawl_push_work',{
    method:'POST',headers:{apikey:token,authorization:'Bearer '+token,'content-type':'application/json'},
    body:JSON.stringify({op,body}),signal:AbortSignal.timeout(15000),
  })
  if (!result.ok) throw new Error('Outbox request failed')
  return await result.json() as T
}
async function dispatch(job: Job, jwt: string) {
  const host = job.environment === 'production' ? 'api.push.apple.com' : 'api.sandbox.push.apple.com'
  let state = 'retry'
  try {
    const result = await fetch(`https://${host}/3/device/${job.token}`, {
      method:'POST',
      headers:{
        authorization:'bearer '+jwt,
        'apns-topic':env('APNS_BUNDLE_ID'),
        'apns-push-type':'alert',
        'apns-priority':'10',
        'apns-expiration':String(Math.floor(Date.now()/1000)+900),
        'apns-collapse-id':job.job_id,
        'content-type':'application/json',
      },
      body:JSON.stringify({aps:{alert:{title:job.title,body:job.kind==='next_stop'
        ? 'The next stop is coming up. Open the crawl for details.'
        : 'Open the crawl for the update.'},sound:'default'}}),
      signal:AbortSignal.timeout(12000),
    })
    if (result.ok) state = 'sent'
    else {
      const error = await result.json().catch(()=>({}))
      if (result.status === 410 || error.reason === 'BadDeviceToken') state = 'dead'
    }
  } catch { }
  await rpc('ack',{job_id:job.job_id,token:job.token,state})
  return state
}
Deno.serve(async request => {
  if (request.method !== 'POST') return new Response(null,{status:405})
  const expected = env('XMAS_PUSH_SECRET')
  if (expected.length < 32 || !(await secretMatches(request.headers.get('x-xmas-dispatch')||'',expected))) {
    return Response.json({error:'Unauthorized'},{status:401})
  }
  if (['APNS_PRIVATE_KEY','APNS_TEAM_ID','APNS_KEY_ID','APNS_BUNDLE_ID','SUPABASE_SERVICE_ROLE_KEY'].some(name=>!env(name))) {
    return Response.json({error:'Push credentials pending'},{status:503})
  }
  try {
    const jwt = await apnsJWT()
    const jobs = await rpc<Job[]>('claim')
    const totals = {sent:0,retry:0,dead:0}
    for (let i = 0; i < jobs.length; i += 12) {
      const batch = await Promise.allSettled(jobs.slice(i,i+12).map(job=>dispatch(job,jwt)))
      for (const item of batch) {
        const state = item.status==='fulfilled' ? item.value : 'retry'
        if (state==='sent'||state==='retry'||state==='dead') totals[state]++
      }
    }
    return Response.json(totals)
  } catch {
    return Response.json({error:'Push delivery unavailable'},{status:503})
  }
})
