// Edits a trip's highlight reel with OpenAI: looks at small copies of the candidate photos,
// picks the stops and photos worth showing, writes the title, captions and closing line, and
// directs the edit: a colour look, the pace, and for each photo where its subject is (for the
// crop), a camera move and the transition into it. The app renders the video itself from this
// plan with its built-in filters; nothing here changes the photos. If this function isn't
// deployed or fails, the app plans the reel on the phone instead.
//
// Signed-in users only, so nobody else can spend the OpenAI key: the app sends its session token
// and this checks it with Supabase Auth before doing anything. (The gateway's own JWT check lets
// requests through with a new-style publishable key, so it can't be relied on here.) The key
// lives in the project's secrets, never in the app.
//
// Works with OpenAI or any OpenAI-compatible router (Token Router, OpenRouter, ...): it uses the
// Chat Completions API, which routers support, and reads the router's address from OPENAI_BASE_URL.
//
// Setup:
//   supabase secrets set OPENAI_API_KEY=... [OPENAI_BASE_URL=https://<router>/v1] [OPENAI_MODEL=...] --project-ref <project ref>
//   supabase functions deploy highlight-reel --project-ref <project ref>

import OpenAI from "npm:openai@7.61.0";
import { createClient } from "npm:@supabase/supabase-js@2.49.4";

const MODEL = Deno.env.get("OPENAI_MODEL") ?? "gpt-6.2-astra";
/** A router's OpenAI-compatible address; unset means OpenAI itself. */
const BASE_URL = Deno.env.get("OPENAI_BASE_URL") || undefined;
const MAX_STOPS = 10;
const MAX_PHOTOS_PER_STOP = 6;
/** Base64 characters per photo (~150 KB of JPEG); the app sends ~384 px thumbnails. */
const MAX_IMAGE_CHARS = 200_000;

type Photo = { id: string; by: string; time: string; image?: string | null; note?: string | null };
type Stop = { id: string; name: string; city?: string | null; day: number; photos: Photo[] };
type ReelRequest = { tripName: string; dates: string; places: string[]; people: string[]; stops: Stop[] };

const INSTRUCTIONS = `You make short highlight reels of group trips for a photo-sharing app.
You get the trip, its stops in time order, and photos from each stop with who took them.
Pick the stops and photos that tell the trip best, and write the words that go on screen.

- Choose 3 to 6 stops (all of them if there are fewer), kept in time order. Favour stops with
  striking or lively photos and a mix of places.
- For each chosen stop, choose 1 to 3 of its own photos, best first. Prefer sharp, well-composed
  shots with people or a clear sense of place, and spread picks across the people who took them.
  Skip near-duplicates.
- caption: up to 6 words naming or evoking the stop, in plain language, no emoji. Use the stop's
  real name when it has one.
- title: up to 5 words for the whole trip. subtitle: one short line, such as where and when.
  outro: one warm closing line of up to 10 words.

Then direct the edit like a video editor:
- look: one colour grade for the whole reel that suits the photos and mood: natural (leave the
  colours), warm (golden, sunny), film (faded, nostalgic), vivid (punchy, saturated), cool (crisp,
  blue), mono (black and white, for moody or dramatic sets). Use natural when unsure.
- pace: slow for calm, scenic trips; fast for busy, lively ones; otherwise medium.
- For each chosen photo, a shot:
  - focus_x, focus_y: where the main subject is, 0 to 1 from the left and from the top (faces,
    a landmark, the most interesting part). 0.5, 0.5 when there's no clear subject.
  - motion: push_in toward a subject, pull_out to reveal a wide scene, pan_left or pan_right
    across landscapes and wide shots. Vary it from photo to photo.
  - transition into the photo: crossfade (gentle, use for the first photo of each stop), slide
    (moving on), zoom (energy, a reveal), whip (fast, playful), flash (a big moment, use rarely).
    Don't repeat the same transition more than twice in a row.
- Only use stop and photo ids from the input. Photos marked as drawn stand-ins are demo data:
  choose among them using the stop and description, and caption from the stop's name.`;

const SCHEMA = {
  type: "object",
  properties: {
    title: { type: "string" },
    subtitle: { type: "string" },
    outro: { type: "string" },
    look: { type: "string", enum: ["natural", "warm", "film", "vivid", "cool", "mono"] },
    pace: { type: "string", enum: ["slow", "medium", "fast"] },
    stops: {
      type: "array",
      items: {
        type: "object",
        properties: {
          stop_id: { type: "string" },
          caption: { type: "string" },
          shots: {
            type: "array",
            items: {
              type: "object",
              properties: {
                photo_id: { type: "string" },
                focus_x: { type: "number" },
                focus_y: { type: "number" },
                motion: { type: "string", enum: ["push_in", "pull_out", "pan_left", "pan_right"] },
                transition: { type: "string", enum: ["crossfade", "zoom", "slide", "whip", "flash"] },
              },
              required: ["photo_id", "focus_x", "focus_y", "motion", "transition"],
              additionalProperties: false,
            },
          },
        },
        required: ["stop_id", "caption", "shots"],
        additionalProperties: false,
      },
    },
  },
  required: ["title", "subtitle", "outro", "look", "pace", "stops"],
  additionalProperties: false,
};

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Use POST." }, 405);
  if (!(await isSignedIn(req))) return json({ error: "Sign in to make highlight reels." }, 401);
  const apiKey = Deno.env.get("OPENAI_API_KEY");
  if (!apiKey) return json({ error: "OPENAI_API_KEY isn't set for this project." }, 503);

  let body: ReelRequest;
  try {
    body = clean(await req.json());
  } catch (error) {
    return json({ error: `Bad request: ${(error as Error).message}` }, 400);
  }

  // One user message: the trip as text, then each stop's photos as labelled images.
  const content: OpenAI.Chat.ChatCompletionContentPart[] = [{
    type: "text",
    text: `Trip: ${body.tripName}\nDates: ${body.dates}\nPlaces: ${body.places.join(", ")}\n` +
      `People: ${body.people.join(", ")}\nStops: ${body.stops.length}`,
  }];
  for (const stop of body.stops) {
    content.push({
      type: "text",
      text: `Stop ${stop.id}: ${stop.name}${stop.city ? `, ${stop.city}` : ""} (day ${stop.day})`,
    });
    for (const photo of stop.photos) {
      const label = `Photo ${photo.id} at stop ${stop.id}, taken by ${photo.by} at ${photo.time}.`;
      if (photo.image) {
        content.push({ type: "text", text: label });
        content.push({ type: "image_url", image_url: { url: `data:image/jpeg;base64,${photo.image}`, detail: "low" } });
      } else {
        content.push({ type: "text", text: `${label} ${photo.note ?? "No image."}` });
      }
    }
  }

  const openai = new OpenAI({ apiKey, baseURL: BASE_URL });
  try {
    const response = await openai.chat.completions.create({
      model: MODEL,
      messages: [{ role: "system", content: INSTRUCTIONS }, { role: "user", content }],
      response_format: { type: "json_schema", json_schema: { name: "highlight_reel", strict: true, schema: SCHEMA } },
    });
    const choice = response.choices[0];
    if (!choice?.message?.content || choice.finish_reason !== "stop") {
      return json({ error: `The model stopped early (${choice?.finish_reason ?? "no answer"}).` }, 502);
    }
    // The app checks every id against the trip again, so a bad pick can't break the reel.
    return json(JSON.parse(choice.message.content));
  } catch (error) {
    if (error instanceof OpenAI.APIError) {
      return json({ error: `The AI service said ${error.status}: ${error.message}` }, 502);
    }
    return json({ error: (error as Error).message }, 500);
  }
});

/** True when the request carries a valid session token for a user of this project. */
async function isSignedIn(req: Request): Promise<boolean> {
  const token = req.headers.get("Authorization")?.match(/^Bearer (.+)$/)?.[1];
  if (!token) return false;
  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false } },
  );
  const { data, error } = await supabase.auth.getUser(token);
  return !error && !!data.user;
}

/** Checks the shape and trims everything to the limits, so a big or odd request can't run up the bill. */
function clean(input: unknown): ReelRequest {
  const body = input as ReelRequest;
  if (!body || typeof body.tripName !== "string" || !Array.isArray(body.stops)) {
    throw new Error("expected tripName and stops");
  }
  const text = (value: unknown, limit = 120) => String(value ?? "").slice(0, limit);
  return {
    tripName: text(body.tripName),
    dates: text(body.dates),
    places: (Array.isArray(body.places) ? body.places : []).slice(0, 10).map((p) => text(p)),
    people: (Array.isArray(body.people) ? body.people : []).slice(0, 20).map((p) => text(p, 60)),
    stops: body.stops.slice(0, MAX_STOPS).map((stop) => ({
      id: text(stop.id, 40),
      name: text(stop.name),
      city: stop.city ? text(stop.city) : null,
      day: Number(stop.day) || 1,
      photos: (Array.isArray(stop.photos) ? stop.photos : []).slice(0, MAX_PHOTOS_PER_STOP).map((photo) => ({
        id: text(photo.id, 40),
        by: text(photo.by, 60),
        time: text(photo.time, 20),
        image: typeof photo.image === "string" && photo.image.length <= MAX_IMAGE_CHARS ? photo.image : null,
        note: photo.note ? text(photo.note, 200) : null,
      })),
    })),
  };
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}
