[English](#english) | [Español](#español)

# SmartPot-AI Formal Verification

---

<a id="english"></a>

## English

This directory holds the formal specification for the signed continual-learning supply chain and atomic `ArcSwap` hot reload, complemented by Rust Kani symbolic proofs (`src/kani_proofs.rs`) and `proptest` suites (`tests/property_verification.rs`):

- `tla/SignedModelHotReload.tla`: Models `trainer_readings` (`WITH security_barrier`), real-only training & erasure (`H17`), two-file atomic `os.replace` (`H16`), Ed25519 + BLAKE2b + 16 control-case fail-closed verification, atomic all-or-nothing multi-species `Registry::reload`, lock-free `ArcSwap::rcu` in `Registry::install` (`H15`), and isolation of Trainer 503 responses from the inference `CircuitBreaker`.
- Negative mutations: `SignedModelHotReload_Mut_NoEd25519Check`, `SignedModelHotReload_Mut_PartialMultiSpeciesReload`, and `SignedModelHotReload_Mut_SharedInferenceBreaker`.
- Trace validation: `tla/SignedModelHotReload_Trace.tla` validates real NDJSON traces emitted by `tests/tla_trace.rs` and `SmartPot-Trainer/tests/test_tla_trace.py`.

### Running Locally

```bash
# Run TLC positive spec + 3 negative mutations
python ../.github/tools/formal/run_tlc.py --suite ../.github/tools/formal/suite.json --filter SignedModelHotReload

# Emit real Rust execution trace and validate in TLC
SMARTPOT_TLA_TRACE_DIR=/tmp/smartpot-traces cargo test --test tla_trace --locked
python ../.github/tools/formal/run_tlc.py \
  --spec formal/tla/SignedModelHotReload_Trace.tla \
  --trace-file /tmp/smartpot-traces/signed_model_ai.ndjson --coverage 0 --workers 1

# Run proptest and Dockerized Kani symbolic proofs
cargo test --test property_verification --locked
docker run --rm -v "$PWD:/work" smartpot-kani:latest --output-format terse
```

---

<a id="español"></a>

## Español

Este directorio contiene la especificación formal de la cadena de suministro de modelos firmados y la recarga atómica en caliente con `ArcSwap`, complementada por pruebas simbólicas Kani en Rust (`src/kani_proofs.rs`) y pruebas basadas en propiedades `proptest` (`tests/property_verification.rs`):

- `tla/SignedModelHotReload.tla`: Modela `trainer_readings` (`WITH security_barrier`), entrenamiento exclusivo sobre cultivos `REAL` y borrado (`H17`), reemplazo atómico en dos archivos `os.replace` (`H16`), verificación fail-closed Ed25519 + BLAKE2b + 16 casos de control, recarga atómica todo-o-nada `Registry::reload`, `ArcSwap::rcu` en `Registry::install` (`H15`) y aislamiento de respuestas 503 del Trainer respecto al `CircuitBreaker` de inferencia.
- Mutaciones negativas: `SignedModelHotReload_Mut_NoEd25519Check`, `SignedModelHotReload_Mut_PartialMultiSpeciesReload` y `SignedModelHotReload_Mut_SharedInferenceBreaker`.
- Validación de trazas: `tla/SignedModelHotReload_Trace.tla` valida trazas NDJSON reales emitidas por `tests/tla_trace.rs` y `SmartPot-Trainer/tests/test_tla_trace.py`.

### Ejecución Local

```bash
# Ejecutar especificación positiva + 3 mutaciones negativas en TLC
python ../.github/tools/formal/run_tlc.py --suite ../.github/tools/formal/suite.json --filter SignedModelHotReload

# Emitir traza real de Rust y validarla en TLC
SMARTPOT_TLA_TRACE_DIR=/tmp/smartpot-traces cargo test --test tla_trace --locked
python ../.github/tools/formal/run_tlc.py \
  --spec formal/tla/SignedModelHotReload_Trace.tla \
  --trace-file /tmp/smartpot-traces/signed_model_ai.ndjson --coverage 0 --workers 1

# Ejecutar proptest y pruebas simbólicas Kani en Docker
cargo test --test property_verification --locked
docker run --rm -v "$PWD:/work" smartpot-kani:latest --output-format terse
```
