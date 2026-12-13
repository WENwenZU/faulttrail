///| Dual-target (JS + Wasm) pure MoonBit example demonstrating canonical
/// evidence sealing, tamper detection (Located v2 -> Located v1), and a 36-case
/// deterministic cross-backend digest summary.

///|
fn make_batch_case(case_id : Int32) -> @session.Session {
  let len = 3 + case_id % 9
  let ids : Array[String] = []
  for i = 0; i < len; i = i + 1 {
    if case_id % 6 == 5 && i == 1 {
      ids.push("v|\{case_id}_x")
    } else {
      ids.push("c\{case_id}-\{i}")
    }
  }
  let seq = @version.Sequence::from_ids(ids).unwrap()
  let mode = case_id % 6
  let limits = if mode == 5 {
    @engine.Limits::new(100, 1)
  } else {
    @engine.Limits::new(1000, 100000)
  }
  let attempt_limit = 1 + case_id % 2
  let s = @session.Session::start(seq, limits~, attempt_limit~).unwrap()
  match mode {
    0 => {
      let _ = s.observe(0, @engine.Passed).unwrap()
      let _ = s.observe(1, @engine.Failed).unwrap()
    }
    1 => {
      let _ = s.observe(0, @engine.Passed).unwrap()
      let _ = s.observe(len - 1, @engine.Failed).unwrap()
      let sk = s.observe(1, @engine.Skipped).unwrap()
      if case_id % 4 == 1 {
        let _ = s.retract(sk.id).unwrap()
      }
    }
    2 => {
      let _ = s.observe(0, @engine.Passed).unwrap()
      for i = 1; i < len - 1; i = i + 1 {
        let probe = match i % 3 {
          0 => @engine.BuildFailed
          1 => @engine.TimedOut
          _ => @engine.Undetermined
        }
        for _a = 0; _a < attempt_limit; _a = _a + 1 {
          let _ = s.observe(i, probe, may_retry=true).unwrap()
        }
      }
      let _ = s.observe(len - 1, @engine.Failed).unwrap()
    }
    3 => {
      let _ = s.observe(len - 1, @engine.Passed).unwrap()
      let _ = s.observe(0, @engine.Failed).unwrap()
    }
    4 => {
      let obs = s.observe(0, @engine.Passed).unwrap()
      if case_id % 2 == 0 {
        let _ = s.retract(obs.id).unwrap()
      }
    }
    _ => {
      let _ = s.observe(0, @engine.Passed).unwrap()
      let _ = s.observe(len - 1, @engine.Failed).unwrap()
    }
  }
  s
}

///|
fn main {
  // 1. Baseline Case A: v0 passed, v2 failed, v1 passed -> Located(v2)
  let seq = @version.Sequence::from_ids(["v0", "v1", "v2"]).unwrap()
  let baseline = @session.Session::start(seq).unwrap()
  let _ = baseline.observe(0, @engine.Passed).unwrap()
  let _ = baseline.observe(2, @engine.Failed).unwrap()
  let _ = baseline.observe(1, @engine.Passed).unwrap()

  let manifest = @seal.create_seal(baseline).unwrap()
  let anchor = manifest.digests.seal_sha256

  println("seal_sha256: \{manifest.digests.seal_sha256}")
  println("events_sha256: \{manifest.digests.events_sha256}")
  println("original_outcome: \{@seal.sealed_outcome_summary(manifest.outcome)}")

  // 2. Verify untouched baseline
  let ok_report = @seal.verify_session(
    manifest,
    baseline,
    expected_sha256=Some(anchor),
  )
  println(
    "baseline_verify: status=\{ok_report.status.code()} anchor=\{ok_report.integrity.expected_anchor.code()} diffs=\{ok_report.diffs.length()}",
  )

  // 3. Tampered Case B: #2 v1 passed -> failed -> Located(v1)
  let tampered = @session.Session::start(seq).unwrap()
  let _ = tampered.observe(0, @engine.Passed).unwrap()
  let _ = tampered.observe(2, @engine.Failed).unwrap()
  let _ = tampered.observe(1, @engine.Failed).unwrap()

  let bad_report = @seal.verify_session(
    manifest,
    tampered,
    expected_sha256=Some(anchor),
  )
  let cur_out = match bad_report.replay.current_outcome {
    Some(o) => @seal.sealed_outcome_summary(o)
    None => "unavailable"
  }
  let changed_text = match bad_report.replay.outcome_changed {
    Some(true) => "true"
    Some(false) => "false"
    None => "unavailable"
  }
  println("tampered_outcome: \{cur_out}")
  println(
    "tampered_verify: status=\{bad_report.status.code()} anchor=\{bad_report.integrity.expected_anchor.code()} outcome_changed=\{changed_text} diffs=\{bad_report.diffs.length()}",
  )
  for d in bad_report.diffs {
    println("diff: \{d.kind.code()} | \{d.section} | \{d.detail}")
  }

  // 4. 36-case deterministic batch digest fold for JS vs Wasm byte-exact comparison
  let fold = StringBuilder::StringBuilder()
  let mut verified_ok : Int32 = 0
  let mut tamper_caught : Int32 = 0
  for cid = 0; cid < 36; cid = cid + 1 {
    let s = make_batch_case(cid)
    let m = @seal.create_seal(s).unwrap()
    let r = @seal.verify_session(
      m,
      s,
      expected_sha256=Some(m.digests.seal_sha256),
    )
    if r.status == @seal.Verified {
      verified_ok = verified_ok + 1
    }
    let _ = s.observe(0, @engine.Passed).unwrap()
    let r2 = @seal.verify_session(
      m,
      s,
      expected_sha256=Some(m.digests.seal_sha256),
    )
    if r2.status == @seal.ChangedOrMismatch {
      tamper_caught = tamper_caught + 1
    }
    fold.write_string("\{cid}:\{m.digests.seal_sha256}:\{m.outcome.kind}\n")
  }
  let batch_sha = @seal.sha256_utf8(fold.to_string())
  println(
    "batch_36: verified=\{verified_ok}/36 tamper_caught=\{tamper_caught}/36 digest=\{batch_sha}",
  )
}
