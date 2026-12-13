#!/usr/bin/env node
/**
 * measure-bpm.js — Session A acceptance math (BPM ground truth).
 *
 * No dependencies; Node >= 18.
 *
 * Usage:
 *   node docs/acceptance/measure-bpm.js [labeled.csv] [observed.csv]
 *
 * Defaults:
 *   docs/acceptance/labeled.csv   (instructor ground truth)
 *   docs/acceptance/observed.csv  (app output recorded from the ReviewQueue)
 *
 * Both CSVs share the header:
 *   track_title,true_bpm,app_bpm,app_confidence,octave_flagged
 *
 * labeled.csv  — fill track_title + true_bpm. The other columns stay empty.
 * observed.csv — fill track_title + app_bpm + app_confidence + octave_flagged.
 *                true_bpm stays empty.
 * Rows are joined on track_title (trimmed, exact).
 * octave_flagged accepts 1/0, true/false, yes/no.
 *
 * ---------------------------------------------------------------------------
 * ONE-CLICK SEMANTICS (defined here because the acceptance bars depend on it)
 * ---------------------------------------------------------------------------
 * The ReviewQueue exposes exactly one ×2/÷2 control. A row is "correctable by
 * one click" when the true BPM is within ±2 of the app value, OR within ±2 of
 * app_bpm × 2, OR within ±2 of app_bpm ÷ 2. That is one press, never two.
 *
 * A SILENT OCTAVE ERROR is a row where the app value is an octave away from the
 * truth (not within ±2, but within ±2 of app_bpm × 2 or app_bpm ÷ 2) while
 * octave_flagged is false — i.e. the app never surfaced the ambiguity. Such a
 * row may still count as "correctable by one click" and remain a silent error;
 * the two metrics are independent on purpose.
 *
 * ---------------------------------------------------------------------------
 * BARS (exit 0 only if ALL are met; otherwise exit 1)
 * ---------------------------------------------------------------------------
 *   - automatic within ±2 BPM ............ >= 90%
 *   - within ±2 after <= 1 ×2/÷2 ......... >= 98%
 *   - silent octave errors ............... == 0
 *
 * The script prints per-row results and a per-bar PASS/FAIL line, then exits.
 */

"use strict";

const fs = require("node:fs");
const path = require("node:path");

const TOLERANCE = 2;
const BARS = { auto: 0.9, corrected: 0.98, silentOctave: 0 };

function parseCsv(text) {
  const rows = [];
  let row = [];
  let field = "";
  let inQuotes = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (inQuotes) {
      if (c === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field += c;
      }
    } else if (c === '"') {
      inQuotes = true;
    } else if (c === ",") {
      row.push(field);
      field = "";
    } else if (c === "\n") {
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else if (c !== "\r") {
      field += c;
    }
  }
  if (field.length > 0 || row.length > 0) {
    row.push(field);
    rows.push(row);
  }
  return rows.filter((r) => r.some((v) => v.trim() !== ""));
}

function readTable(file) {
  const text = fs.readFileSync(file, "utf8");
  const rows = parseCsv(text);
  if (rows.length === 0) return [];
  const header = rows[0].map((h) => h.trim());
  return rows.slice(1).map((r) => {
    const obj = {};
    header.forEach((name, index) => {
      obj[name] = (r[index] ?? "").trim();
    });
    return obj;
  });
}

function number(value) {
  if (value === undefined || value === null || String(value).trim() === "") {
    return null;
  }
  const parsed = Number(value);
  return Number.isFinite(parsed) ? parsed : null;
}

function flag(value) {
  return ["1", "true", "yes", "y"].includes(String(value).trim().toLowerCase());
}

const pad = (value, width) => String(value).padEnd(width);
const padStart = (value, width) => String(value).padStart(width);
const pct = (value) => `${(value * 100).toFixed(1)}%`;

function main() {
  const labeledPath =
    process.argv[2] || path.join(__dirname, "labeled.csv");
  const observedPath =
    process.argv[3] || path.join(__dirname, "observed.csv");

  let labeled;
  let observed;
  try {
    labeled = readTable(labeledPath);
    observed = readTable(observedPath);
  } catch (error) {
    console.error(`ERROR: could not read input CSV: ${error.message}`);
    process.exit(1);
  }

  const observedByTitle = new Map();
  for (const entry of observed) {
    if (entry.track_title) observedByTitle.set(entry.track_title, entry);
  }

  const rows = [];
  const problems = [];
  for (const labeledRow of labeled) {
    const title = labeledRow.track_title;
    if (!title) continue;
    const trueBpm = number(labeledRow.true_bpm);
    if (trueBpm === null) {
      problems.push(`labeled row "${title}": missing/non-numeric true_bpm`);
      continue;
    }
    const observedRow = observedByTitle.get(title);
    if (!observedRow) {
      problems.push(`labeled row "${title}": no matching observed row`);
      continue;
    }
    const appBpm = number(observedRow.app_bpm);
    if (appBpm === null) {
      problems.push(`observed row "${title}": missing/non-numeric app_bpm`);
      continue;
    }

    const delta = Math.abs(appBpm - trueBpm);
    const byDouble = Math.abs(appBpm * 2 - trueBpm) <= TOLERANCE;
    const byHalf = Math.abs(appBpm / 2 - trueBpm) <= TOLERANCE;
    const octaveOff = !(delta <= TOLERANCE) && (byDouble || byHalf);
    const flagged = flag(observedRow.octave_flagged);

    rows.push({
      title,
      trueBpm,
      appBpm,
      confidence: observedRow.app_confidence || "-",
      flagged,
      auto: delta <= TOLERANCE,
      corrected: delta <= TOLERANCE || byDouble || byHalf,
      silentOctave: octaveOff && !flagged,
    });
  }

  const total = rows.length;
  if (total === 0) {
    console.error("ERROR: no matched rows. Fill labeled.csv and observed.csv first.");
    for (const problem of problems) console.error(`  - ${problem}`);
    process.exit(1);
  }

  const autoCount = rows.filter((r) => r.auto).length;
  const correctedCount = rows.filter((r) => r.corrected).length;
  const silentCount = rows.filter((r) => r.silentOctave).length;
  const autoRate = autoCount / total;
  const correctedRate = correctedCount / total;

  const rule = "=".repeat(78);
  console.log(rule);
  console.log("BPM calibration — Session A acceptance");
  console.log(rule);
  console.log(`labeled:  ${labeledPath}`);
  console.log(`observed: ${observedPath}`);
  console.log(`matched rows: ${total}   (skipped: ${problems.length})`);
  console.log("-".repeat(78));
  console.log(
    `${pad("track_title", 32)} ${padStart("true", 6)} ${padStart("app", 6)} ` +
      `${pad("conf", 7)} ${pad("flag", 4)} ${pad("auto", 4)} ${pad("1click", 6)} note`
  );
  for (const row of rows) {
    const note = row.silentOctave ? "SILENT OCTAVE" : "";
    console.log(
      `${pad(row.title.slice(0, 32), 32)} ${padStart(row.trueBpm, 6)} ` +
        `${padStart(row.appBpm, 6)} ${pad(row.confidence.slice(0, 7), 7)} ` +
        `${pad(row.flagged ? "yes" : "no", 4)} ${pad(row.auto ? "yes" : "no", 4)} ` +
        `${pad(row.corrected ? "yes" : "no", 6)} ${note}`
    );
  }
  console.log("-".repeat(78));

  const autoPass = autoRate >= BARS.auto;
  const correctedPass = correctedRate >= BARS.corrected;
  const silentPass = silentCount <= BARS.silentOctave;

  console.log(
    `automatic ±${TOLERANCE} BPM:        ${autoCount}/${total} = ${pct(autoRate)} ` +
      `(bar >= ${pct(BARS.auto)})  ${autoPass ? "PASS" : "FAIL"}`
  );
  console.log(
    `one-click (±${TOLERANCE}, <=1 ×2/÷2): ${correctedCount}/${total} = ${pct(correctedRate)} ` +
      `(bar >= ${pct(BARS.corrected)})  ${correctedPass ? "PASS" : "FAIL"}`
  );
  console.log(
    `silent octave errors:       ${silentCount}          ` +
      `(bar == ${BARS.silentOctave})      ${silentPass ? "PASS" : "FAIL"}`
  );
  console.log(rule);

  if (problems.length > 0) {
    console.log(`NOTE: ${problems.length} row(s) excluded — fix the CSVs and re-run:`);
    for (const problem of problems) console.log(`  - ${problem}`);
    console.log(rule);
  }

  const pass = autoPass && correctedPass && silentPass;
  console.log(pass ? "RESULT: PASS (all bars met)" : "RESULT: FAIL (bars unmet)");
  process.exit(pass ? 0 : 1);
}

main();
