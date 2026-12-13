import Foundation

/// Production BeatThis! ONNX Runtime engine.
///
/// ⚠️ **Mac-step spike — not wired in this build.** The plan's Step 3 escalation
/// clause applies: this Linux authoring environment has no Swift toolchain, no
/// Xcode, and no ONNX Runtime. Writing C-API tensor/allocator code that has
/// never been compiled or run against the runtime would be speculation, not
/// working code, so this engine deliberately reports a named error instead of
/// faking inference. Detection is fully implemented and tested behind the
/// `BeatInferenceEngine` seam; only this adapter is pending.
///
/// Do **not** swap in Essentia (AGPL-3.0), madmom/TempoCNN (NC weights) or aubio
/// (GPL-3.0) to make this compile. BeatThis! `small0`/`final0` are MIT
/// (code + weights) and remain the pinned engine.
///
/// ## Mac-step wiring checklist
/// 1. Vendor the ONNX Runtime macOS arm64 dylib (pin the exact runtime version)
///    and add it as a dynamic library to the app target. The app is
///    non-sandboxed, so library validation is not a blocker.
/// 2. Vendor `small0.onnx` (~8.1 MB) and `final0.onnx` (~78 MB) as bundle
///    resources. Do **not** put a guessed download URL or checksum in
///    `Package.swift`; record the real files and hashes when they exist.
/// 3. Add a C bridging header (`Ort`) for the ONNX Runtime C API and implement
///    `infer(_:)` here:
///    - create one cached `OrtEnv` / `OrtSessionOptions` (intra-op threads = 1
///      per the single background queue),
///    - create one `OrtSession` per model file, load the input/output names from
///      the model metadata rather than hard-coding,
///    - input: mono float32 PCM at 32 kHz. BeatThis! ONNX accepts 32 kHz mono;
///      resample the detector's `request.sampleRate` (e.g. 44.1/48 kHz) to
///      32 kHz here, or confirm the exported model's built-in resampler and
///      record that in the result's analyzer version,
///    - output: beat and downbeat frame logits/activations. Convert frame
///      indices to seconds with the model's hop size and emit `Beat`s with
///      `isDownbeat` from the downbeat head. Validate output shape and throw
///      `BeatInferenceError.invalidModelOutput` on mismatch — never silently
///      return an empty grid.
/// 4. Pin the analyzer version string to include model + runtime versions
///    (spec: "pinned model+runtime versions recorded per result") and add the
///    synthetic-click regression fixtures from `BPMTests` as a parity check.
/// 5. Verify `final0` retry latency (~15 s/track) and `small0` (~5 s/track) on
///    Apple Silicon before enabling the retry policy in production.
struct BeatThisONNXEngine: BeatInferenceEngine {
    func infer(_ request: BeatInferenceRequest) throws -> [Beat] {
        throw BeatInferenceError.unavailableOnThisBuild
    }
}
