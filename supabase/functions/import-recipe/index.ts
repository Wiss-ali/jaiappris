// Ma Maison — importe une recette depuis un lien (Marmiton, 750g, blogs…)
// Lit les données « schema.org/Recipe » (JSON-LD) de la page et renvoie une recette propre.
// Réservé aux utilisateurs connectés de l'app.
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (o: unknown, s = 200) =>
  new Response(JSON.stringify(o), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

const badHost = (h: string) => {
  h = h.toLowerCase();
  return h === "localhost" || h.endsWith(".local") || h.endsWith(".internal") || h.endsWith(".localhost") ||
    /^\d+\.\d+\.\d+\.\d+$/.test(h) || h.includes(":") || h.startsWith("[") || !h.includes(".");
};
const ENT: Record<string, string> = { eacute: "é", egrave: "è", ecirc: "ê", euml: "ë", agrave: "à", acirc: "â", auml: "ä", ccedil: "ç", icirc: "î", iuml: "ï", ocirc: "ô", ouml: "ö", ugrave: "ù", ucirc: "û", uuml: "ü", oelig: "œ", aelig: "æ", Eacute: "É", Egrave: "È", Agrave: "À", Ccedil: "Ç", laquo: "«", raquo: "»", deg: "°", hellip: "…", ndash: "–", mdash: "—", lsquo: "‘", ldquo: "“", rdquo: "”", frac12: "½", frac14: "¼", frac34: "¾", times: "×", middot: "·", euro: "€" };
const dec = (s: unknown) =>
  String(s ?? "")
    .replace(/<[^>]+>/g, " ")
    .replace(/&amp;/g, "&").replace(/&quot;/g, '"').replace(/&#0?39;|&apos;|&rsquo;/g, "'")
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&nbsp;/g, " ")
    .replace(/&#(\d+);/g, (_, n) => String.fromCharCode(+n))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCharCode(parseInt(n, 16)))
    .replace(/&([a-z]+);/gi, (m, n) => ENT[n] ?? m)
    .replace(/\s+/g, " ").trim();

// deno-lint-ignore no-explicit-any
function findRecipe(node: any): any {
  if (!node) return null;
  if (Array.isArray(node)) { for (const n of node) { const r = findRecipe(n); if (r) return r; } return null; }
  if (typeof node === "object") {
    const t = node["@type"]; const ts = Array.isArray(t) ? t : [t];
    if (ts.some((x) => String(x).toLowerCase() === "recipe")) return node;
    for (const k of ["@graph", "mainEntity", "mainEntityOfPage", "itemListElement"]) {
      if (node[k]) { const r = findRecipe(node[k]); if (r) return r; }
    }
  }
  return null;
}
// deno-lint-ignore no-explicit-any
function steps(ins: any): string[] {
  const out: string[] = [];
  // deno-lint-ignore no-explicit-any
  const walk = (x: any): void => {
    if (!x) return;
    if (typeof x === "string") { x.split(/\n+/).forEach((s) => { s = dec(s); if (s) out.push(s); }); return; }
    if (Array.isArray(x)) { x.forEach(walk); return; }
    if (x.itemListElement) return walk(x.itemListElement);
    if (x.text) return walk(x.text);
    if (x.name) return walk(x.name);
  };
  walk(ins);
  return out.slice(0, 80);
}
const mins = (d: unknown) => {
  const m = String(d || "").match(/P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?/i);
  return m ? (+m[1] || 0) * 1440 + (+m[2] || 0) * 60 + (+m[3] || 0) : 0;
};
// deno-lint-ignore no-explicit-any
const img = (i: any): string => !i ? "" : typeof i === "string" ? i : Array.isArray(i) ? img(i[0]) : (i.url || i.contentUrl || "");
const concat = (a: Uint8Array[]) => {
  let n = 0; for (const x of a) n += x.length;
  const o = new Uint8Array(n); let i = 0; for (const x of a) { o.set(x, i); i += x.length; } return o;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    // La passerelle Supabase a déjà vérifié la signature du jeton : on exige un utilisateur connecté.
    const tok = (req.headers.get("authorization") || "").split(".")[1] || "";
    let role = "";
    try { role = JSON.parse(atob(tok.replace(/-/g, "+").replace(/_/g, "/"))).role; } catch { /* */ }
    if (role !== "authenticated") return json({ error: "Connecte-toi pour importer une recette" }, 401);

    const { url } = await req.json();
    let u: URL;
    try { u = new URL(String(url).trim()); } catch { return json({ error: "Lien invalide" }, 400); }
    if (!/^https?:$/.test(u.protocol) || badHost(u.hostname)) return json({ error: "Lien non autorisé" }, 400);

    const ctl = new AbortController(); const tm = setTimeout(() => ctl.abort(), 12000);
    // Redirections suivies à la main pour revérifier chaque adresse (pas d'accès au réseau interne)
    let r: Response | null = null;
    for (let hop = 0; hop < 4; hop++) {
      r = await fetch(u.href, {
        signal: ctl.signal, redirect: "manual",
        headers: {
          "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
          "Accept": "text/html,application/xhtml+xml", "Accept-Language": "fr-FR,fr;q=0.9",
        },
      });
      const loc = r.status >= 300 && r.status < 400 ? r.headers.get("location") : null;
      if (!loc) break;
      try { u = new URL(loc, u); } catch { clearTimeout(tm); return json({ error: "Lien invalide" }, 400); }
      if (!/^https?:$/.test(u.protocol) || badHost(u.hostname)) { clearTimeout(tm); return json({ error: "Lien non autorisé" }, 400); }
      r = null;
    }
    if (!r || !r.ok || !r.body) { clearTimeout(tm); return json({ error: `Page inaccessible (${r ? r.status : "trop de redirections"})` }, 502); }
    if (!/html|xml/i.test(r.headers.get("content-type") || "text/html")) { clearTimeout(tm); return json({ error: "Ce lien n’est pas une page de recette" }, 400); }
    const reader = r.body.getReader(); const chunks: Uint8Array[] = []; let size = 0;
    while (true) { const { done, value } = await reader.read(); if (done) break; size += value.length; chunks.push(value); if (size > 4e6) break; }
    clearTimeout(tm);
    const html = new TextDecoder().decode(concat(chunks));

    // deno-lint-ignore no-explicit-any
    let rec: any = null;
    for (const m of html.matchAll(/<script[^>]*type=["']?application\/ld\+json["']?[^>]*>([\s\S]*?)<\/script>/gi)) {
      try { rec = findRecipe(JSON.parse(m[1].trim())); } catch { /* JSON abîmé : on passe */ }
      if (rec) break;
    }
    if (!rec) return json({ error: "Pas de recette reconnue sur cette page" }, 404);
    const y = Array.isArray(rec.recipeYield) ? rec.recipeYield[0] : rec.recipeYield;
    return json({
      name: dec(rec.name) || "Recette",
      image: img(rec.image),
      ingredients: (rec.recipeIngredient || rec.ingredients || []).map(dec).filter(Boolean).slice(0, 80),
      steps: steps(rec.recipeInstructions),
      servings: parseInt(String(y || "")) || 0,
      minutes: mins(rec.totalTime) || (mins(rec.cookTime) + mins(rec.prepTime)),
      url: u.href,
      site: u.hostname.replace(/^www\./, ""),
    });
  } catch (e) {
    return json({ error: (e as Error).name === "AbortError" ? "La page met trop de temps à répondre" : "Import impossible" }, 500);
  }
});
