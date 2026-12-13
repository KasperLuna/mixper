#!/usr/bin/env node
// Generates tiny, copyright-free audio fixtures for IngestTests.
// Run from this directory: node generate.js
const fs = require("fs");
const path = require("path");

const SAMPLE_RATE = 44100;
const SECONDS = 0.25;
const FREQUENCY = 440;
const FRAMES = Math.round(SAMPLE_RATE * SECONDS);

function pcm16() {
  const samples = Buffer.alloc(FRAMES * 2);
  for (let i = 0; i < FRAMES; i++) {
    const value = Math.round(Math.sin((2 * Math.PI * FREQUENCY * i) / SAMPLE_RATE) * 12000);
    samples.writeInt16LE(value, i * 2);
  }
  return samples;
}

function writeWav(file, samples) {
  const header = Buffer.alloc(44);
  header.write("RIFF", 0, "ascii");
  header.writeUInt32LE(36 + samples.length, 4);
  header.write("WAVE", 8, "ascii");
  header.write("fmt ", 12, "ascii");
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20); // PCM
  header.writeUInt16LE(1, 22); // mono
  header.writeUInt32LE(SAMPLE_RATE, 24);
  header.writeUInt32LE(SAMPLE_RATE * 2, 28); // byte rate
  header.writeUInt16LE(2, 32); // block align
  header.writeUInt16LE(16, 34); // bits per sample
  header.write("data", 36, "ascii");
  header.writeUInt32LE(samples.length, 40);
  fs.writeFileSync(file, Buffer.concat([header, samples]));
}

function writeAiff(file, samples) {
  const channels = 1;
  const bits = 16;
  const comm = Buffer.alloc(8 + 18);
  comm.write("COMM", 0, "ascii");
  comm.writeUInt32BE(18, 4);
  comm.writeUInt16BE(channels, 8);
  comm.writeUInt32BE(FRAMES, 10);
  comm.writeUInt16BE(bits, 14);
  // 44100 Hz as an 80-bit IEEE 754 extended float.
  Buffer.from([0x40, 0x0e, 0xac, 0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]).copy(comm, 16);

  const audio = Buffer.alloc(FRAMES * 2);
  for (let i = 0; i < FRAMES; i++) {
    audio.writeInt16BE(samples.readInt16LE(i * 2), i * 2);
  }
  const ssnd = Buffer.alloc(8 + 8 + audio.length);
  ssnd.write("SSND", 0, "ascii");
  ssnd.writeUInt32BE(8 + audio.length, 4);
  ssnd.writeUInt32BE(0, 8); // offset
  ssnd.writeUInt32BE(0, 12); // block size
  audio.copy(ssnd, 16);

  const form = Buffer.alloc(12);
  form.write("FORM", 0, "ascii");
  form.writeUInt32BE(4 + comm.length + ssnd.length, 4);
  form.write("AIFF", 8, "ascii");
  fs.writeFileSync(file, Buffer.concat([form, comm, ssnd]));
}

function mp3Frames(count) {
  // MPEG-1 Layer III, 44.1 kHz, 128 kbps, mono. All-zero side info decodes to
  // silence; 417 bytes per frame including the 4-byte header.
  const frameLength = 417;
  const frame = Buffer.alloc(frameLength);
  frame[0] = 0xff;
  frame[1] = 0xfb;
  frame[2] = 0x90;
  frame[3] = 0xc0;
  return Buffer.concat(Array.from({ length: count }, () => frame));
}

const samples = pcm16();
writeWav(path.join(__dirname, "tone.wav"), samples);
writeAiff(path.join(__dirname, "tone.aiff"), samples);

const mp3 = mp3Frames(10);
const mp3Path = path.join(__dirname, "tone.mp3");
fs.writeFileSync(mp3Path, mp3);
// A header plus a partial frame: no complete frame, so decode must fail.
fs.writeFileSync(path.join(__dirname, "truncated.mp3"), mp3.subarray(0, 100));

console.log("fixtures written:", fs.readdirSync(__dirname).filter((f) => f !== "generate.js").join(", "));
