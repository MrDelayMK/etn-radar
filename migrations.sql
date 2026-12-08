-- Migrationen fuer BEREITS BESTEHENDE Datenbanken.
--
-- Nur noetig, wenn die Datenbank angelegt wurde, BEVOR eine dieser Spalten
-- existierte. Bei einer frischen Datenbank stehen sie schon im CREATE TABLE
-- in schema.sql - dann schlaegt hier jede Zeile mit "duplicate column name"
-- fehl, und genau das ist in Ordnung.
--
-- Anwenden:
--   npm run db:migrate          (remote, D1)
--   npm run db:migrate:local    (lokale SQLite-Datei)
--
-- Beide Wege gehen ueber scripts/apply-migrations.mjs, das jede Zeile
-- EINZELN ausfuehrt und "duplicate column name" stillschweigend ueberspringt,
-- jeden anderen Fehler aber weiterreicht. Bewusst nicht ueber
-- `wrangler d1 execute --file`: das bricht beim ersten Fehler ab.
--
-- Neue Spalte ergaenzt? Hier eine Zeile anhaengen UND oben in schema.sql ins
-- CREATE TABLE aufnehmen.

ALTER TABLE addresses ADD COLUMN exchange_signale TEXT;
ALTER TABLE bridge_events ADD COLUMN unvollstaendig INTEGER NOT NULL DEFAULT 0;
ALTER TABLE network_daily ADD COLUMN top1000_share REAL;
ALTER TABLE bridge_event_runs ADD COLUMN zurueck_bis TEXT;

-- Ab hier auch CREATE-Anweisungen: der Anwender (scripts/apply-migrations.mjs)
-- fuehrt jede Zeile einzeln aus, und CREATE ... IF NOT EXISTS ist auf einer
-- bestehenden Datenbank folgenlos. Dieselben Anweisungen stehen in schema.sql,
-- damit eine frische Datenbank sie gleich mitbekommt.
CREATE TABLE IF NOT EXISTS feedback (
  id        INTEGER PRIMARY KEY AUTOINCREMENT,
  ts        TEXT NOT NULL,
  nachricht TEXT NOT NULL,
  absender  TEXT,
  seite     TEXT,
  ip_hash   TEXT
);
CREATE INDEX IF NOT EXISTS idx_feedback_ts ON feedback(ts);
CREATE TABLE IF NOT EXISTS price_history (
  day   TEXT PRIMARY KEY,
  preis REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS bridge_transfers (
  id          TEXT PRIMARY KEY,
  day         TEXT NOT NULL,
  timestamp   TEXT NOT NULL,
  to_address  TEXT NOT NULL,
  etn         REAL NOT NULL,
  value_wei   TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_bridge_transfers_day ON bridge_transfers(day);
CREATE INDEX IF NOT EXISTS idx_bridge_transfers_etn ON bridge_transfers(etn);
CREATE TABLE IF NOT EXISTS bridge_scan (
  id                INTEGER PRIMARY KEY CHECK (id = 1),
  neuestes_bekannt  TEXT,
  aeltestes_bekannt TEXT,
  cursor            TEXT,
  fertig            INTEGER NOT NULL DEFAULT 0,
  seiten_gesamt     INTEGER NOT NULL DEFAULT 0,
  aktualisiert_am   TEXT
);
CREATE TABLE IF NOT EXISTS kennzahlen (
  id           INTEGER PRIMARY KEY CHECK (id = 1),
  daten        TEXT NOT NULL,             -- JSON-Block, siehe src/ingest.js
  snapshot_id  INTEGER,
  erstellt_am  TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS daily_ranks (
  address   TEXT NOT NULL,
  day       TEXT NOT NULL,               -- YYYY-MM-DD
  rank_pos  INTEGER NOT NULL,
  PRIMARY KEY (address, day)
);
CREATE INDEX IF NOT EXISTS idx_daily_ranks_day ON daily_ranks(day);
CREATE TABLE IF NOT EXISTS live_abrufe (
  address    TEXT PRIMARY KEY,
  geholt_am  TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_live_abrufe_zeit ON live_abrufe(geholt_am);

ALTER TABLE snapshots ADD COLUMN rows_written INTEGER;

CREATE INDEX IF NOT EXISTS idx_addresses_markiert ON addresses(hash) WHERE label_type IS NOT NULL OR is_excluded = 1 OR is_contract = 1;
CREATE TABLE IF NOT EXISTS kurs_marken (
  schluessel   TEXT PRIMARY KEY,          -- ath | atl | hoch_12m
  preis        REAL NOT NULL,
  tag          TEXT,                      -- YYYY-MM-DD
  quelle       TEXT,
  gesetzt_am   TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS besuche (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  ts           TEXT NOT NULL,             -- Ende des Besuchs
  tag          TEXT NOT NULL,             -- YYYY-MM-DD
  besucher     TEXT NOT NULL,             -- Kurz-Hash aus IP + Tag
  dauer_s      INTEGER NOT NULL,          -- aktive Zeit auf der Seite
  klicks       INTEGER NOT NULL DEFAULT 0,
  bereiche     TEXT,                      -- besuchte Reiter, kommagetrennt
  einstieg     TEXT,                      -- Reiter, mit dem begonnen wurde
  herkunft     TEXT,                      -- Referrer-Domain, ohne Pfad
  geraet       TEXT                       -- mobil | desktop
);
CREATE INDEX IF NOT EXISTS idx_besuche_tag ON besuche(tag);
CREATE INDEX IF NOT EXISTS idx_besuche_besucher ON besuche(tag, besucher);

-- ---------------------------------------------------------------
-- Eingefrorene Zustaende rund um den Migrations-Stichtag.
--
-- WARUM EINE EIGENE TABELLE, obwohl network_daily denselben Tag ohnehin
-- traegt: Der Stichtag kommt genau einmal. Faellt der Ingest an diesem Tag
-- aus, waere die Zeile fuer immer weg - und es gibt keinen zweiten Versuch.
-- Hier steht sie als Ganzes, unabhaengig davon, ob spaeter jemand
-- network_daily ausduennt oder eine Spalte umbaut.
--
-- Gefuellt wird NICHT rueckwirkend, sondern am jeweiligen Tag selbst aus dem
-- laufenden Snapshot (src/ingest.js, Abschnitt 7e). Der erste Marker (T-90)
-- faellt auf den 02.11.2026 - damit laeuft das Verfahren drei Monate lang im
-- Echtbetrieb, bevor es auf den einen Tag ankommt, der zaehlt.
--
-- ON CONFLICT DO NOTHING ist Absicht: ein einmal gesetzter Marker darf sich
-- nie mehr aendern, sonst waere "vorher" kein Vorher mehr.
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS stichtag (
  schluessel  TEXT PRIMARY KEY,          -- T-90 | T-30 | T-7 | T0 | T+7 | T+30 | T+90
  tag         TEXT NOT NULL,             -- YYYY-MM-DD, auf den sich der Marker bezieht
  daten       TEXT NOT NULL,             -- JSON, siehe src/ingest.js
  gesetzt_am  TEXT NOT NULL
);

-- Fuer "welche Wallets gibt es erst nach dem Stichtag". Ohne Index waere das
-- ein Durchlauf durch alle erfassten Adressen.
CREATE INDEX IF NOT EXISTS idx_addresses_first_seen ON addresses(first_seen);

-- Erster Besuch dieses Geraets, TAGGENAU und ohne Uhrzeit.
--
-- Das ist bewusst KEIN Erkennungsmerkmal: an einem Tag tragen hunderte Geraete
-- denselben Wert, Besuche lassen sich darueber nicht miteinander verbinden.
-- Er beantwortet genau eine Frage - "war dieses Geraet schon an einem
-- frueheren Tag hier" - und keine weitere.
--
-- Der Wert steht im Browser des Besuchers (etnr_erst) und wird beim Melden
-- mitgeschickt. Wer seine Seitendaten loescht oder ein anderes Geraet nimmt,
-- gilt wieder als neu; die Zahl untertreibt also eher, als dass sie uebertreibt.
ALTER TABLE besuche ADD COLUMN erstbesuch TEXT;

-- Tagessummen aller Abfluesse aus der Bridge (src/bridge-tage.js). Daraus
-- entsteht der Bridge-Bestand bis zum Start im Maerz 2024 zurueck. Betraege in
-- Wei als TEXT, wie ueberall, wo aufsummiert wird.
CREATE TABLE IF NOT EXISTS bridge_tage (
  day             TEXT PRIMARY KEY,
  abfluss_wei     TEXT NOT NULL,
  abfluss_anzahl  INTEGER NOT NULL,
  zufluss_wei     TEXT NOT NULL DEFAULT '0'
);
-- Der angefangene aelteste Tag, der mit dem Cursor ins naechste Haeppchen
-- wandert, und der Bridge-Bestand zu Beginn des letzten Laufs als Anker.
ALTER TABLE bridge_scan ADD COLUMN uebertrag TEXT;
ALTER TABLE bridge_scan ADD COLUMN anker_wei TEXT;
ALTER TABLE bridge_scan ADD COLUMN anker_zeit TEXT;

-- Minutenbudget fuer Explorer-Abrufe, die Besucher ausloesen (Suche nach
-- unbekannten Adressen, Money Flow). Eine Zeile je Abruf mit den Anfragen, die
-- er gekostet hat. Siehe liveBudget in src/index.js.
CREATE TABLE IF NOT EXISTS live_budget (
  id      INTEGER PRIMARY KEY AUTOINCREMENT,
  ts      TEXT NOT NULL,
  art     TEXT NOT NULL,             -- suche | fluss
  kosten  INTEGER NOT NULL           -- Explorer-Anfragen dieses Abrufs
);
CREATE INDEX IF NOT EXISTS idx_live_budget_ts ON live_budget(ts);

-- Wallets je schneller Stufe (Humpback bis Octopus), einmal am Tag beim
-- ersten Snapshot geschrieben. Grundlage fuer die 7-Tage-Veraenderung auf der
-- Tiers-Seite; die Census-Stufen vergleichen stattdessen zwei tier_census-Tage.
CREATE TABLE IF NOT EXISTS tier_tage (
  day    TEXT NOT NULL,                  -- YYYY-MM-DD
  tier   TEXT NOT NULL,                  -- humpback|whale|shark|dolphin|fish|octopus
  count  INTEGER NOT NULL,
  PRIMARY KEY (day, tier)
);

-- Chain-Reiter (src/chain.js). Transaktionen je Tag aus dem Tages-Chart des
-- Explorers, nur abgeschlossene Tage.
CREATE TABLE IF NOT EXISTS chain_tage (
  day       TEXT PRIMARY KEY,               -- YYYY-MM-DD
  tx_count  INTEGER
);
-- Holder und Transfers der beobachteten Oekosystem-Tokens (src/chain-tokens.js),
-- ein Stand je Tag und Token; der letzte Abruf des Tages gewinnt.
CREATE TABLE IF NOT EXISTS token_tage (
  day        TEXT NOT NULL,
  address    TEXT NOT NULL,                 -- lowercase
  holders    INTEGER,
  transfers  INTEGER,
  supply     TEXT,                          -- ganze Token, als Text
  abgerufen  TEXT NOT NULL,
  PRIMARY KEY (day, address)
);
-- Frisch verifizierte Contracts fuer "New on chain" und die Kachel dazu.
CREATE TABLE IF NOT EXISTS chain_contracts (
  address      TEXT PRIMARY KEY,            -- lowercase
  name         TEXT,
  impl_name    TEXT,                        -- bei Proxys die Implementierung
  verified_at  TEXT NOT NULL,
  tx_count     INTEGER,
  abgerufen    TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_chain_contracts_verified ON chain_contracts(verified_at);

-- Marktkapitalisierung der 300 groessten Coins fuer den What-if-Vergleich.
-- Einmal taeglich aus dem Snapshot-Lauf (src/marketcaps.js); der Worker liest nur.
CREATE TABLE IF NOT EXISTS coin_caps (
  id          TEXT PRIMARY KEY,             -- CoinGecko-Id, z.B. "bitcoin"
  symbol      TEXT NOT NULL,                -- BTC
  name        TEXT NOT NULL,
  rang        INTEGER,                      -- Platz nach Marktkapitalisierung
  market_cap  REAL,                         -- in US-Dollar
  abgerufen   TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_coin_caps_rang ON coin_caps(rang);

-- Wallets unterhalb der Top N, die der woechentliche Census mitliest (bis zur
-- Plankton-Grenze). Eigene Tabelle, damit der 30-Minuten-Snapshot sie nicht
-- mitlesen muss. pos = Reihenfolge nach Bestand beim Census (1 = groesstes);
-- aus den Top N gefallene Wallets kommen mit kleinerem pos oben dazu.
CREATE TABLE IF NOT EXISTS census_wallets (
  address      TEXT PRIMARY KEY,
  pos          INTEGER NOT NULL,
  rank_pos     INTEGER,                      -- Platz in der ganzen Liste beim Census
  balance_wei  TEXT NOT NULL,
  etn          REAL NOT NULL,
  etn_vorher   REAL,                         -- Bestand beim vorigen Census
  tx_count     INTEGER,
  is_contract  INTEGER NOT NULL DEFAULT 0,
  name         TEXT,                         -- .etn-Name oder Contract-Name
  gesehen      TEXT NOT NULL,                -- Census bzw. Abgang aus den Top N
  aktualisiert TEXT                          -- letzter Live-Abruf
);
CREATE INDEX IF NOT EXISTS idx_census_wallets_pos ON census_wallets(pos);
-- Contracts unter den Census-Wallets, fuer "Services only" ohne Volldurchlauf.
CREATE INDEX IF NOT EXISTS idx_census_wallets_contract ON census_wallets(pos) WHERE is_contract = 1;
-- Wo in census_wallets eine Bestandsgrenze liegt: erste Position mit etn < grenze
-- (pos_unter) bzw. etn <= grenze (pos_bis). Vom Census geschrieben, damit das
-- Leaderboard Filter und Seiten ohne Suche ueber alle Zeilen findet.
CREATE TABLE IF NOT EXISTS census_grenzen (
  grenze     REAL PRIMARY KEY,
  pos_unter  INTEGER NOT NULL,
  pos_bis    INTEGER NOT NULL
);

-- Wallets ausserhalb der Top N: wann ihr Verlauf zuletzt beim Explorer geholt
-- wurde (eine Anfrage, erst wenn jemand das Wallet oeffnet). Die Punkte selbst
-- liegen in daily_balances mit source = 'besuch'. vollstaendig = 1, wenn die
-- erste Seite schon bis zur allerersten Bewegung zurueckreichte.
CREATE TABLE IF NOT EXISTS verlauf_abrufe (
  address      TEXT PRIMARY KEY,
  geholt_am    TEXT NOT NULL,
  vollstaendig INTEGER NOT NULL DEFAULT 0
);

-- ---------------------------------------------------------------
-- ElectroSwap: Tokenpreise und Wallet-Tokenbestaende
--
-- Preise kommen aus der ElectroSwap-API (siehe src/electroswap.js) und werden
-- hoechstens stuendlich geholt, Bestaende je Wallet hoechstens alle zwoelf
-- Stunden - jeder Abruf kostet Credits.
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS token_preise (
  address      TEXT PRIMARY KEY,             -- klein geschrieben
  symbol       TEXT,
  name         TEXT,
  decimals     INTEGER NOT NULL DEFAULT 18,
  total_supply REAL,
  preis_usd    REAL,
  preis_etn    REAL,
  aktualisiert TEXT                          -- letzter Preisabruf
);
CREATE TABLE IF NOT EXISTS wallet_tokens (
  address   TEXT NOT NULL,
  token     TEXT NOT NULL,                   -- '-' merkt nur den Abrufzeitpunkt
  menge_wei TEXT NOT NULL,
  gesehen   TEXT NOT NULL,
  PRIMARY KEY (address, token)
);
-- Kleine Merkzettel des ElectroSwap-Clients, etwa eine Zwangspause nach 429.
CREATE TABLE IF NOT EXISTS electroswap_status (
  schluessel TEXT PRIMARY KEY,
  wert       TEXT
);

-- Tageskerzen der verfolgten Tokens (ElectroSwap), fuer die kleine Kurve auf
-- den Token-Karten. Einmal am Tag geholt, acht Tage reichen fuer 7 Tage Kurve
-- plus Vergleichswert.
CREATE TABLE IF NOT EXISTS token_kerzen (
  address TEXT NOT NULL,
  tag     TEXT NOT NULL,                    -- YYYY-MM-DD
  schluss REAL NOT NULL,                    -- Schlusskurs in USD
  PRIMARY KEY (address, tag)
);

-- NFT-Sammlungen: Bodenpreis von ElectroSwap (woechentlich) und welche
-- Sammlung ein Wallet haelt (vom Explorer, beim Oeffnen, dann 24 h).
CREATE TABLE IF NOT EXISTS nft_sammlungen (
  address      TEXT PRIMARY KEY,
  name         TEXT,
  symbol       TEXT,
  supply       INTEGER,
  floor_etn    REAL,                        -- Bodenpreis in ETN
  besitzer     INTEGER,
  angebote     INTEGER,
  aktualisiert TEXT
);
CREATE TABLE IF NOT EXISTS wallet_nfts (
  address   TEXT NOT NULL,
  sammlung  TEXT NOT NULL,                  -- '-' merkt nur den Abrufzeitpunkt
  anzahl    INTEGER NOT NULL,
  name      TEXT,
  symbol    TEXT,
  gesehen   TEXT NOT NULL,
  PRIMARY KEY (address, sammlung)
);

-- Wann ein Token zum ersten Mal in der ElectroSwap-Liste auftauchte ("neu gelistet").
ALTER TABLE token_preise ADD COLUMN zuerst_gesehen TEXT;

-- Logo der NFT-Sammlung (aus /nft/stats) und ob ein Token wirklich gelistet ist.
ALTER TABLE nft_sammlungen ADD COLUMN bild TEXT;
ALTER TABLE token_preise ADD COLUMN gelistet INTEGER NOT NULL DEFAULT 1;


-- Bestand je Token und Tag. ElectroSwap liefert nur das Heute, darum halten
-- wir bei jedem Abruf fest, was drin lag - ab dem ersten Besuch rechnet die
-- Wertkurve mit echten Mengen statt mit der Menge von heute.
CREATE TABLE IF NOT EXISTS wallet_token_tage (
  address TEXT NOT NULL,
  tag     TEXT NOT NULL,
  token   TEXT NOT NULL,
  menge   REAL NOT NULL,
  PRIMARY KEY (address, tag, token)
);

-- Kurspunkte zwischen den Snapshots (siehe schema.sql).
CREATE TABLE IF NOT EXISTS kurs_punkte (
  zeit  TEXT PRIMARY KEY,
  preis REAL NOT NULL,
  cap   REAL
);

-- Was die Zeitplan-Laeufe des Workers zuletzt gemacht haben. Logs von
-- Cloudflare sieht man nur mit Zugang zum Konto; hier steht es in der
-- Datenbank und laesst sich mit einer Abfrage nachlesen - gerade in Zeiten,
-- in denen niemand aktiv am Projekt arbeitet.
CREATE TABLE IF NOT EXISTS worker_status (
  schluessel TEXT PRIMARY KEY,   -- 'waechter' | 'kurspunkt'
  wert       TEXT NOT NULL,      -- JSON des letzten Ergebnisses
  zeit       TEXT NOT NULL
);

-- Die groessten Halter je Oekosystem-Token. Kommt alle sechs Stunden mit dem
-- Token-Lauf (src/chain.js): eine Anfrage je Token, also 16 am Tag. Nur die
-- ersten zehn werden behalten - mehr zeigt die Karte nicht, und die Liste
-- waere sonst eine Kopie des Explorers.
CREATE TABLE IF NOT EXISTS token_halter (
  token     TEXT NOT NULL,            -- Tokenadresse, klein
  pos       INTEGER NOT NULL,         -- 1 = groesster Halter
  address   TEXT NOT NULL,
  menge     REAL NOT NULL,            -- ganze Token
  anteil    REAL,                     -- Anteil am Umlauf, 0..1
  contract  INTEGER NOT NULL DEFAULT 0,
  name      TEXT,
  gesehen   TEXT NOT NULL,
  PRIMARY KEY (token, pos)
);
