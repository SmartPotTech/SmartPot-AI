//! Pruebas basadas en propiedades (`proptest`) sobre el verificador Ed25519/BLAKE2b,
//! las guardas del agente reactivo, el sistema experto, la lógica difusa y el módulo numérico.

use std::collections::HashSet;

use ed25519_dalek::{Signer, SigningKey};
use proptest::prelude::*;
use serde_json::json;
use smartpot_ia::domain::{profile, Parameter};
use smartpot_ia::engine::agent::{decide, Facts, Predictions};
use smartpot_ia::engine::diagnosis::{diagnose, ParameterDiagnosis, Severity, Status};
use smartpot_ia::engine::expert::{InferenceEngine, Memory};
use smartpot_ia::engine::fuzzy;
use smartpot_ia::engine::rules::RULES;
use smartpot_ia::learning::verifier::{
    blake2b_hex, python_canonical, python_float, verify, Verdict,
};
use smartpot_ia::numeric;

fn all_actuators() -> HashSet<String> {
    [
        "WATER_PUMP",
        "UV_LIGHT",
        "FAN",
        "HUMIDIFIER",
        "PH_DOSER",
        "NUTRIENT_DOSER",
    ]
    .into_iter()
    .map(String::from)
    .collect()
}

fn arb_status() -> impl Strategy<Value = Status> {
    prop_oneof![
        Just(Status::Low),
        Just(Status::Optimal),
        Just(Status::High),
        Just(Status::Rest),
    ]
}

fn arb_severity() -> impl Strategy<Value = Severity> {
    prop_oneof![
        Just(Severity::Ok),
        Just(Severity::Warning),
        Just(Severity::Critical),
    ]
}

fn arb_f64_any() -> impl Strategy<Value = f64> {
    prop_oneof![
        Just(0.0),
        Just(-0.0),
        Just(f64::NAN),
        Just(f64::INFINITY),
        Just(f64::NEG_INFINITY),
        Just(f64::MIN_POSITIVE / 2.0),
        -1e18f64..1e18f64,
    ]
}

fn signed_manifest_for(artifact: &str, bytes: &[u8], signing_key: &SigningKey) -> Vec<u8> {
    let mut unsigned = serde_json::Map::new();
    unsigned.insert(
        "artifacts".to_string(),
        json!({ artifact: { "blake2b": blake2b_hex(bytes) } }),
    );
    let canonical = python_canonical(&serde_json::Value::Object(unsigned.clone()));
    let sig = signing_key.sign(canonical.as_bytes());
    unsigned.insert(
        "signature_hex".to_string(),
        json!(hex::encode(sig.to_bytes())),
    );
    serde_json::to_vec(&serde_json::Value::Object(unsigned)).unwrap()
}

proptest! {
    #[test]
    fn verifier_is_fail_closed_under_trusted_key_on_any_tampering(
        artifact in prop::collection::vec(any::<u8>(), 1..64),
        flip_idx in any::<usize>(),
        flip_mask in 1u8..=255u8,
        seed in any::<[u8; 32]>(),
    ) {
        let signing_key = SigningKey::from_bytes(&seed);
        let verifying_key = signing_key.verifying_key();
        let manifest = signed_manifest_for("LETTUCE_inference.json", &artifact, &signing_key);

        // El par íntegro y firmado por la clave confiable siempre valida como Signed.
        prop_assert_eq!(
            verify(&manifest, "LETTUCE_inference.json", &artifact, Some(&verifying_key)),
            Ok(Verdict::Signed)
        );

        // Alterar un solo bit del artefacto invalida BLAKE2b (fail-closed).
        let mut tampered = artifact.clone();
        let pos = flip_idx % tampered.len();
        tampered[pos] ^= flip_mask;
        prop_assert!(verify(&manifest, "LETTUCE_inference.json", &tampered, Some(&verifying_key)).is_err());

        // Firmar con otra clave distinta nunca puede superar la clave de confianza.
        let mut other_seed = seed;
        other_seed[0] ^= 0xFF;
        let other_key = SigningKey::from_bytes(&other_seed);
        let wrong_manifest = signed_manifest_for("LETTUCE_inference.json", &artifact, &other_key);
        prop_assert!(verify(&wrong_manifest, "LETTUCE_inference.json", &artifact, Some(&verifying_key)).is_err());
    }

    #[test]
    fn python_float_and_canonical_never_panic_on_edge_values(
        val in arb_f64_any(),
        text in ".*",
    ) {
        let formatted = python_float(val);
        prop_assert!(!formatted.is_empty());
        let payload = json!({"k": text, "n": if val.is_finite() { val } else { 0.0 }});
        let canon = python_canonical(&payload);
        let wrapped = canon.starts_with('{') && canon.ends_with('}');
        prop_assert!(wrapped);
    }

    #[test]
    fn agent_enforces_night_rest_and_zero_ph_guard_across_all_states(
        light_status in arb_status(),
        ph_status in arb_status(),
        soil_status in arb_status(),
        temp_status in arb_status(),
        sev in arb_severity(),
        raining in any::<bool>(),
        lockout in any::<bool>(),
        resting in any::<bool>(),
        learned_water in prop::option::of(0.0f64..=1.0f64),
        learned_heat in prop::option::of(0.0f64..=1.0f64),
    ) {
        let diags = vec![
            ParameterDiagnosis {
                parameter: Parameter::Brightness,
                value: 10.0,
                status: light_status,
                severity: sev,
                deviation: 1.0,
                message: String::new(),
                recommendation: None,
            },
            ParameterDiagnosis {
                parameter: Parameter::Ph,
                value: 8.5,
                status: ph_status,
                severity: sev,
                deviation: 1.5,
                message: String::new(),
                recommendation: None,
            },
            ParameterDiagnosis {
                parameter: Parameter::SoilMoisture,
                value: 20.0,
                status: soil_status,
                severity: sev,
                deviation: 1.2,
                message: String::new(),
                recommendation: None,
            },
            ParameterDiagnosis {
                parameter: Parameter::Temperature,
                value: 30.0,
                status: temp_status,
                severity: sev,
                deviation: 1.0,
                message: String::new(),
                recommendation: None,
            },
        ];
        let facts = Facts {
            sensor_fault: false,
            raining,
            lockout,
            learned_needs_water: learned_water,
            learned_overheat: learned_heat,
        };
        let actions = decide(
            &diags,
            Predictions {
                ventilation: Some(0.8),
                ph_correction: Some(0.0),
            },
            facts,
            &all_actuators(),
            resting,
            &[],
        );

        if resting {
            prop_assert!(actions.iter().all(|a| !(a.actuator == "UV_LIGHT" && a.action == "ACTIVATE")));
        }
        // Con ph_correction = Some(0.0), jamás se emite PH_DOSER ACTIVATE.
        prop_assert!(actions.iter().all(|a| !(a.actuator == "PH_DOSER" && a.action == "ACTIVATE")));
    }

    #[test]
    fn rules_fuzzy_and_numeric_never_panic_or_produce_nan_on_finite_inputs(
        temp in -20.0f64..=60.0,
        humidity in 0.0f64..=100.0,
        brightness in 0.0f64..=200_000.0,
        ph in 0.0f64..=14.0,
        tds in 0.0f64..=10_000.0,
        soil in 0.0f64..=100.0,
        hour in 0u8..24u8,
        mut nums in prop::collection::vec(-1e6f64..1e6f64, 1..64),
    ) {
        let lettuce = profile("LETTUCE").unwrap();
        let vals = [
            Some(temp),
            Some(humidity),
            Some(brightness),
            Some(ph),
            Some(tds),
            Some(soil),
        ];
        let diags = diagnose(lettuce, &vals, Some(hour));
        let deviations: Vec<(Parameter, f64)> = diags.iter().map(|d| (d.parameter, d.deviation)).collect();
        let health = fuzzy::health_index(&deviations);
        prop_assert!(health.index.is_finite());
        prop_assert!((0.0..=100.0).contains(&health.index));

        let mut mem = Memory::default();
        for d in &diags {
            let idx = d.parameter.index();
            mem.status[idx] = Some(d.status);
            mem.severity[idx] = Some(d.severity);
            mem.value[idx] = Some(d.value);
        }
        let conclusions = InferenceEngine::new(&RULES).run(&mut mem);
        for c in &conclusions {
            prop_assert!(c.certainty.is_finite());
        }

        prop_assert!(numeric::pairwise_sum(&nums).is_finite());
        prop_assert!(numeric::py_sum(nums.iter().copied()).is_finite());
        prop_assert!(numeric::mean(&nums).is_finite());
        prop_assert!(numeric::std(&nums).is_finite());
        prop_assert!(numeric::median(&mut nums).is_finite());
    }
}
