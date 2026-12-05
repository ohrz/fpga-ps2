#!/usr/bin/env node
// ----------------------------------------------------------------------------------
//  Title      : ASD-STE100 check of the Markdown files of fpga-ps2
//  File       : ste-check.mjs
//  Author     : Konstantin Schmidt (mr_pleasant@gmx.de)
//  Company    : OHRZ
//  Created    : 2026-11-21
// ----------------------------------------------------------------------------------
//  Description: node ste-check.mjs [--all] [--quiet] FILE.md...
//               Uses the rule engine of the ASD-STE100 clone (_Checkouts/ASD-STE100,
//               lib/ste-engine.js, strict mode, PLAN D5 and O2). The script removes the
//               parts that are not text before the check: code blocks, inline code, links,
//               text in double quotes (examples and words of the user) and table borders.
//               Each block (paragraph, list item, table row) is checked alone, thus each
//               finding has a line number.
//               Errors (exit code 1): unapproved words, semicolons, contractions, Latin
//               abbreviations, phrasal verbs, perfect and progressive tenses, and a passive
//               voice that names the agent ("by").
//               Notes (no error): sentence length, noun clusters, paragraph length (not for a
//               table row). The engine finds them with heuristics, and the tables have many
//               false findings.
//               --all prints each note, --quiet prints only the summary of each file.
//               Environment: STE_ENGINE=<path of ste-engine.js>.
// ----------------------------------------------------------------------------------
//  Copyright (c) 2026 by OHRZ
// ----------------------------------------------------------------------------------
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const enginePath = process.env.STE_ENGINE || resolve(root, '_Checkouts/ASD-STE100/lib/ste-engine.js');
const { validateText } = await import(pathToFileURL(enginePath).href);

const ERROR_TYPES = new Set(['UNAPPROVED_WORD', 'SEMICOLON', 'CONTRACTION', 'LATIN_ABBREVIATION',
                             'PHRASAL_VERB', 'VERB_TENSE']);

const args = process.argv.slice(2);
const showAll = args.includes('--all');
const quiet = args.includes('--quiet');
const files = args.filter(a => !a.startsWith('--'));
if (files.length === 0) {
    console.error('usage: ste-check.mjs [--all] [--quiet] FILE.md...');
    process.exit(2);
}

// Text of one line without the parts that are not English text.
function cleanLine(line) {
    return line
        .replace(/`[^`]*`/g, 'X')                       // inline code
        .replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')        // links: keep the link text
        .replace(/https?:\/\/\S+/g, 'X')                 // bare URLs
        .replace(/"[^"]*"/g, 'X')                        // examples and quotes in double quotes
        .replace(/„[^“]*“/g, 'X')                        // German quotes of the user
        .replace(/\*\*|__/g, '')                         // bold
        .replace(/^\s*#+\s*/, '')                        // heading marks
        .replace(/^\s*([-*+]|\d+[a-z]?\.)\s+/, '');      // list marks
}

// Blocks of a Markdown file: {line, text}. A table row is one block, each cell one sentence.
function blocks(text) {
    const out = [];
    let cur = null;
    let fence = false;
    const flush = () => { if (cur && cur.text.trim()) out.push(cur); cur = null; };
    text.split('\n').forEach((raw, i) => {
        const n = i + 1;
        if (/^\s*(```|~~~)/.test(raw)) { flush(); fence = !fence; return; }
        if (fence) return;
        if (/^ {4,}\S/.test(raw) && (!cur || /^\s*$/.test(text.split('\n')[i - 1] || ''))) { flush(); return; }
        if (/^\s*$/.test(raw)) { flush(); return; }
        if (/^\s*\|/.test(raw)) {
            flush();
            if (/^\s*\|[\s:|-]+\|\s*$/.test(raw)) return;                 // table border
            const cells = raw.trim().replace(/^\||\|$/g, '').split('|').map(c => cleanLine(c).trim());
            out.push({ line: n, table: true, text: cells.filter(Boolean).map(c => /[.!?:]$/.test(c) ? c : c + '.').join(' ') });
            return;
        }
        if (/^\s*([-*+]|\d+[a-z]?\.)\s+/.test(raw)) flush();                // a new list item
        if (/^#/.test(raw)) { flush(); out.push({ line: n, text: cleanLine(raw) + '.' }); return; }
        if (!cur) cur = { line: n, text: '' };
        cur.text += ' ' + cleanLine(raw);
    });
    flush();
    return out;
}

let totalErrors = 0;
for (const file of files) {
    const text = readFileSync(file, 'utf8');
    let sentences = 0;
    let errors = 0;
    const notes = {};
    for (const b of blocks(text)) {
        const r = validateText(b.text, { mode: 'strict' });
        sentences += r.totalSentences;
        for (const s of r.sentences) {
            for (const is of s.issues) {
                const isError = ERROR_TYPES.has(is.type) || (is.type === 'PASSIVE_VOICE' && !is.permitted);
                if (isError) {
                    errors++;
                    if (!quiet) console.log(`${file}:${b.line}: ${is.type}: ${is.message}\n    ${s.text.slice(0, 200)}`);
                } else if (!is.permitted && !(b.table && is.type === 'PARAGRAPH_LENGTH')) {
                    notes[is.type] = (notes[is.type] || 0) + 1;
                    if (showAll) console.log(`${file}:${b.line}: note ${is.type}: ${is.message}\n    ${s.text.slice(0, 200)}`);
                }
            }
        }
    }
    const noteText = Object.entries(notes).map(([k, v]) => `${k.toLowerCase()} ${v}`).join(', ') || 'none';
    console.log(`${errors === 0 ? 'PASS' : 'FAIL'} ${file}: ${sentences} sentences, ${errors} errors, notes: ${noteText}`);
    totalErrors += errors;
}
process.exit(totalErrors === 0 ? 0 : 1);
