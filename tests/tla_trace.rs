//! Emisión opt-in de traza NDJSON desde `Registry::reload` y `Registry::install` reales
//! para validar refinamiento contra `SignedModelHotReload_Trace.tla`.

mod common;

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::PathBuf;

use common::state_with;
use smartpot_ia::learning::bundle::Bundle;

fn learned_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests")
        .join("fixtures")
        .join("learned")
}

fn emit(lines: &[serde_json::Value]) {
    let Ok(dir) = std::env::var("SMARTPOT_TLA_TRACE_DIR") else {
        return;
    };
    if dir.is_empty() {
        return;
    }
    let dir = PathBuf::from(dir);
    fs::create_dir_all(&dir).expect("create trace dir");
    let path = dir.join("signed_model_ai.ndjson");
    let mut file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(path)
        .expect("open trace file");
    for line in lines {
        writeln!(file, "{}", line).expect("write trace line");
    }
}

#[tokio::test]
async fn emits_signed_model_hot_reload_trace_for_tlc_validation() {
    let trusted_key = fs::read_to_string(learned_dir().join("trusted_key.txt"))
        .unwrap()
        .trim()
        .to_string();
    let dir = tempfile::tempdir().unwrap();

    // Estado inicial: LETTUCE v1 firmado y activo.
    fs::copy(
        learned_dir().join("LETTUCE_inference.json"),
        dir.path().join("LETTUCE_inference.json"),
    )
    .unwrap();
    fs::copy(
        learned_dir().join("LETTUCE_manifest.json"),
        dir.path().join("LETTUCE_manifest.json"),
    )
    .unwrap();

    let dir_str = dir.path().to_string_lossy().to_string();
    let state = state_with(&[
        ("MODELS_DIR", dir_str.as_str()),
        ("TRUSTED_MODEL_PUBLIC_KEY_HEX", trusted_key.as_str()),
    ]);
    let initial = state.learned.reload(None).await;
    assert_eq!(initial.reloaded, ["LETTUCE"]);
    let mut trace = Vec::new();

    // 1. Escritura intermedia paso 1: bundle modificado sin actualizar manifiesto (carrera os.replace H16).
    let original_bundle = fs::read(dir.path().join("LETTUCE_inference.json")).unwrap();
    let mut mutated_bundle = original_bundle.clone();
    mutated_bundle.push(b'\n');
    fs::write(dir.path().join("LETTUCE_inference.json"), &mutated_bundle).unwrap();
    trace.push(serde_json::json!({"action": "TrainerExportStep1WriteBundle"}));

    // Recarga concurrente falla en modo fail-closed por discrepancia BLAKE2b y conserva v1.
    trace.push(serde_json::json!({"action": "AiReloadBegin"}));
    let mid = state.learned.reload(None).await;
    assert!(!mid.rejected.is_empty());
    assert!(state.learned.get("LETTUCE").is_some());
    trace.push(serde_json::json!({"action": "AiReloadCommit", "activePrimaryVer": 1}));

    // 2. Restaurar par consistente (paso 2) e inyectar TOMATO sin firma confiable (atomicidad H15).
    fs::write(dir.path().join("LETTUCE_inference.json"), &original_bundle).unwrap();
    trace.push(serde_json::json!({"action": "TrainerExportStep2SignManifest"}));

    fs::write(dir.path().join("TOMATO_inference.json"), &original_bundle).unwrap();
    fs::write(
        dir.path().join("TOMATO_manifest.json"),
        br#"{"artifacts":{"TOMATO_inference.json":{"blake2b":"00"}},"signature_hex":"00"}"#,
    )
    .unwrap();
    trace.push(serde_json::json!({"action": "InjectCorruptSecondaryArtifact", "badSigner": true}));

    trace.push(serde_json::json!({"action": "AiReloadBegin"}));
    let rejected = state.learned.reload(None).await;
    assert!(rejected.reloaded.is_empty());
    assert!(!rejected.rejected.is_empty());
    trace.push(serde_json::json!({"action": "AiReloadCommit", "activePrimaryVer": 1}));

    // 3. Eliminar artefacto corrupto y confirmar convergencia atómica a v2.
    fs::remove_file(dir.path().join("TOMATO_inference.json")).unwrap();
    fs::remove_file(dir.path().join("TOMATO_manifest.json")).unwrap();
    trace.push(serde_json::json!({"action": "RepairSecondaryArtifact"}));

    trace.push(serde_json::json!({"action": "AiReloadBegin"}));
    let ok = state.learned.reload(None).await;
    assert_eq!(ok.reloaded, ["LETTUCE"]);
    assert!(ok.rejected.is_empty());
    trace.push(serde_json::json!({"action": "AiReloadCommit", "activePrimaryVer": 2}));

    // 4. Instalar paquete secundario validado vía ArcSwap::rcu sin perder LETTUCE (H15).
    let mut tomato = Bundle::parse(&original_bundle).unwrap();
    tomato.crop_type = "TOMATO".to_string();
    state.learned.install(tomato);
    assert!(state.learned.get("LETTUCE").is_some());
    assert!(state.learned.get("TOMATO").is_some());
    trace.push(serde_json::json!({"action": "AiInstallValidatedSecondary"}));

    emit(&trace);
}
