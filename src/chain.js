// Chain-Reiter: Tageswerte der ganzen Chain, die beobachteten Oekosystem-Tokens
// und frisch verifizierte Contracts. Laeuft im Snapshot-Lauf mit
// (src/ingest.js) und haengt an derselben Explorer-Drossel.
//
// Explorer-Last:
//   - Tageswerte kosten nichts extra. Den Transaktions-Chart holt der
//     Snapshot ohnehin, hier wird er nur abgelegt.
//   - Tokens und Contracts alle sechs Stunden: 4 Tokens x 3 Anfragen (Stand,
//     Zaehler, groesste Halter) plus eine Seite Contracts = 13 Anfragen, rund
//     52 am Tag.
//
// Der Worker liest nur, was hier abgelegt wird (/api/chain) - null Anfragen
// nach draussen, egal wie viele Leute zuschauen.

import { fetchTokenStand, fetchVerifiedContracts, fetchTokenHolders } from "./blockscout.js";
import { CHAIN_TOKENS } from "./chain-tokens.js";

const TOKEN_TAKT_MS = 6 * 3600000;

// Aeltere Contracts braucht die Seite nicht - "New on chain" zeigt eine Woche,
// die Kachel einen Verlauf aus dem, was seit dem Start gesammelt wurde.
const CONTRACTS_MAX_ALTER_MS = 30 * 86400000;

export async function chainSammeln(env, db, { day, txChart, log = () => {} }) {
  const api = env.EXPLORER_API;
  const ergebnis = { tage: 0, tokens: 0, contracts: 0, halter: 0 };

  // --- Tageswerte ---------------------------------------------------------
  const stmts = [];

  // Transaktionen je Tag, jeder abgeschlossene Tag einmal. Der Explorer
  // rechnet den Chart einmal am Tag fuer den VORTAG: am 14.09. abends endete die
  // Reihe beim 13.09. mit 244.293 - einem Sonntag, so niedrig wie der Sonntag
  // davor. Ein Eintrag mit dem heutigen Datum waere angebrochen und faellt raus.
  const reihe = (txChart ?? [])
    // Beide Schreibweisen: der Explorer hat das Feld im November 2026 von
    // transaction_count auf transactions_count umbenannt.
    .map((d) => ({ day: String(d.date ?? "").slice(0, 10), tx: Number(d.transactions_count ?? d.transaction_count) }))
    .filter((d) => /^\d{4}-\d{2}-\d{2}$/.test(d.day) && Number.isFinite(d.tx) && d.day < day)
    .sort((a, b) => (a.day < b.day ? 1 : -1));
  if (reihe.length) {
    const da = new Set(
      (
        await db
          .prepare("SELECT day FROM chain_tage WHERE tx_count IS NOT NULL AND day >= ?")
          .bind(reihe[reihe.length - 1].day)
          .all()
      ).results.map((r) => r.day)
    );
    const ins = db.prepare(
      "INSERT INTO chain_tage (day, tx_count) VALUES (?,?)" +
        " ON CONFLICT(day) DO UPDATE SET tx_count = excluded.tx_count"
    );
    for (const t of reihe) {
      if (da.has(t.day)) continue;
      stmts.push(ins.bind(t.day, t.tx));
      ergebnis.tage++;
    }
  }

  if (stmts.length) await db.batch(stmts);

  // --- Tokens und Contracts, alle sechs Stunden -----------------------------
  //
  // Der Takt haengt am letzten VERSUCH, nicht am letzten Erfolg: faellt der
  // Explorer aus, soll nicht jeder 30-Minuten-Lauf dieselben elf Anfragen
  // hinterherschicken.
  const letzter = await db
    .prepare("SELECT last_triggered_at AS t FROM job_control WHERE name = 'chain'")
    .first();
  if (letzter?.t && Date.now() - Date.parse(letzter.t) < TOKEN_TAKT_MS) return ergebnis;
  const jetzt = new Date().toISOString();
  await db
    .prepare(
      "INSERT INTO job_control (name, last_triggered_at) VALUES ('chain', ?)" +
        " ON CONFLICT(name) DO UPDATE SET last_triggered_at = excluded.last_triggered_at"
    )
    .bind(jetzt)
    .run();

  const schreiben = [];
  const insToken = db.prepare(
    "INSERT INTO token_tage (day, address, holders, transfers, supply, abgerufen) VALUES (?,?,?,?,?,?)" +
      " ON CONFLICT(day, address) DO UPDATE SET holders = excluded.holders," +
      " transfers = excluded.transfers, supply = excluded.supply, abgerufen = excluded.abgerufen"
  );
  // Die groessten Halter: ersetzt werden sie komplett, sonst blieben alte
  // Plaetze stehen, wenn jemand aus den Top 10 faellt.
  const insHalter = db.prepare(
    "INSERT INTO token_halter (token, pos, address, menge, anteil, contract, name, gesehen)" +
      " VALUES (?,?,?,?,?,?,?,?) ON CONFLICT(token, pos) DO UPDATE SET address = excluded.address," +
      " menge = excluded.menge, anteil = excluded.anteil, contract = excluded.contract," +
      " name = excluded.name, gesehen = excluded.gesehen"
  );
  for (const t of CHAIN_TOKENS) {
    const klein = t.address.toLowerCase();
    let supply = null;
    let dezimalen = 18;
    try {
      const s = await fetchTokenStand(api, t.address);
      supply = s.supply ? Number(s.supply) : null;
      if (s.dezimalen != null) dezimalen = s.dezimalen;
      schreiben.push(insToken.bind(day, klein, s.holders, s.transfers, s.supply, jetzt));
      ergebnis.tokens++;
    } catch (e) {
      log("  Token " + t.symbol + " nicht abrufbar: " + e.message);
    }
    try {
      const halter = await fetchTokenHolders(api, t.address);
      if (halter.length) {
        schreiben.push(db.prepare("DELETE FROM token_halter WHERE token = ?").bind(klein));
        const dezimal = BigInt(10) ** BigInt(dezimalen);
        for (const h of halter) {
          // Ganze Token mit sechs Nachkommastellen: in Wei sind die Mengen
          // groesser als eine Zahl in JavaScript genau traegt.
          const menge = Number(BigInt(h.wei) / (dezimal / 1000000n)) / 1e6;
          schreiben.push(insHalter.bind(klein, h.pos, h.address, menge,
            supply > 0 ? menge / supply : null, h.contract, h.name, jetzt));
        }
        ergebnis.halter = (ergebnis.halter ?? 0) + halter.length;
      }
    } catch (e) {
      log("  Halter von " + t.symbol + " nicht abrufbar: " + e.message);
    }
  }

  try {
    const grenze = Date.now() - CONTRACTS_MAX_ALTER_MS;
    const insContract = db.prepare(
      "INSERT INTO chain_contracts (address, name, impl_name, verified_at, tx_count, abgerufen)" +
        " VALUES (?,?,?,?,?,?) ON CONFLICT(address) DO UPDATE SET name = excluded.name," +
        " impl_name = excluded.impl_name, tx_count = excluded.tx_count, abgerufen = excluded.abgerufen"
    );
    for (const c of await fetchVerifiedContracts(api)) {
      if (Date.parse(c.verified_at) < grenze) continue;
      schreiben.push(insContract.bind(c.address, c.name, c.impl_name, c.verified_at, c.tx_count, jetzt));
      ergebnis.contracts++;
    }
  } catch (e) {
    log("  Verifizierte Contracts nicht abrufbar: " + e.message);
  }

  if (schreiben.length) await db.batch(schreiben);
  return ergebnis;
}
