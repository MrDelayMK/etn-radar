// Betriebszustand der Seite, öffentlich lesbar.
//
// Warum öffentlich: Die Zahlen auf ETN Radar sind nur so viel wert wie ihre
// Frische. Wer wissen will, ob er einer Zahl trauen kann, soll nachsehen
// können, statt es zu raten. Und für den Betreiber ist es der schnellste Weg,
// vom Handy aus zu prüfen, ob alles läuft - Cloudflare-Logs sieht er dort nicht.
//
// Kosten: ein Dutzend max()-Abfragen auf indizierte Spalten, eine Minute
// zwischengespeichert. Keine einzige Anfrage nach draußen.

// Tageswerte rechnen bis zum Ende ihres Tages, und der liegt heute noch in
// der Zukunft - ohne Begrenzung stuende dort "vor -14 Stunden".
const stunden = (iso) => (iso ? Math.max(0, (Date.now() - Date.parse(iso)) / 3600000) : null);

/** Eine Zeile der Tabelle: was es ist, wie alt, und ob das in Ordnung ist. */
function zeile(name, was, stand, sollStunden, hinweis = null) {
  const alt = stunden(stand);
  const zustand = alt == null ? "fehlt" : alt <= sollStunden ? "ok" : alt <= sollStunden * 2 ? "spaet" : "alt";
  return { name, was, stand: stand ?? null, alter_stunden: alt == null ? null : Math.round(alt * 10) / 10,
    soll_stunden: sollStunden, zustand, hinweis };
}

export async function status(db, env) {
  const eins = async (sql) => (await db.prepare(sql).first().catch(() => null)) ?? {};

  const [snap, bridgeTag, netzTag, chainTag, censusLauf, bridgeLauf, kurs, token] = await Promise.all([
    eins("SELECT taken_at AS x FROM snapshots WHERE status='ok' ORDER BY id DESC LIMIT 1"),
    eins("SELECT max(day) AS x FROM bridge_tage"),
    eins("SELECT max(day) AS x FROM network_daily"),
    eins("SELECT max(day) AS x FROM chain_tage WHERE tx_count IS NOT NULL"),
    eins("SELECT taken_at AS x FROM census_runs ORDER BY id DESC LIMIT 1"),
    eins("SELECT taken_at AS x FROM bridge_event_runs ORDER BY id DESC LIMIT 1"),
    eins("SELECT max(zeit) AS x FROM kurs_punkte"),
    eins("SELECT max(aktualisiert) AS x FROM token_preise"),
  ]);

  // Tagesangaben (YYYY-MM-DD) meinen das Ende dieses Tages, sonst gälte ein
  // Eintrag von heute früh um Mitternacht schon als 24 Stunden alt.
  const vomTag = (t) => (t ? t + "T23:59:59Z" : null);

  // Die Seite spricht Englisch - diese Texte stehen direkt dort.
  const quellen = [
    zeile("Snapshot", "balances, ranks, events", snap.x, 1, "every 30 minutes"),
    zeile("ETN price", "header, chart, share posts", kurs.x ?? snap.x, 1, "every 10 minutes"),
    zeile("Bridge scan", "migrations out of the bridge", bridgeLauf.x, 26, "daily"),
    zeile("Bridge daily values", "the curve on the migration page", vomTag(bridgeTag.x), 48, "daily"),
    zeile("Network daily values", "blocks, transactions, addresses", vomTag(netzTag.x), 48, "daily"),
    zeile("Transactions per day", "chart on the home page, recaps", vomTag(chainTag.x), 72, "daily"),
    zeile("Token prices", "chain tab, wallet holdings", token.x, 36, "daily, from ElectroSwap"),
    zeile("Census", "leaderboard down to 25K ETN", censusLauf.x, 8 * 24, "every Sunday"),
  ];

  const laeufe = (
    (await db.prepare("SELECT schluessel, wert, zeit FROM worker_status").all().catch(() => ({ results: [] })))
      .results ?? []
  ).map((r) => {
    let wert = null;
    try { wert = JSON.parse(r.wert); } catch { wert = { roh: String(r.wert).slice(0, 120) }; }
    return { name: r.schluessel, zeit: r.zeit, alter_minuten: Math.round((Date.now() - Date.parse(r.zeit)) / 60000),
      ergebnis: wert?.grund ?? null, ok: wert?.ok !== false };
  });

  const schlimmstes = quellen.reduce(
    (a, q) => (a === "alt" || q.zustand === "alt" ? "alt" : a === "spaet" || q.zustand === "spaet" ? "spaet" : a),
    "ok"
  );

  return {
    gesamt: schlimmstes,
    jetzt: new Date().toISOString(),
    deadline: env.MIGRATION_DEADLINE ?? null,
    quellen,
    laeufe,
  };
}
