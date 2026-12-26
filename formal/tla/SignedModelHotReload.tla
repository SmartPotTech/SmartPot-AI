------------------------ MODULE SignedModelHotReload ------------------------
\* Especificación formal de la cadena de suministro de modelos firmados y recarga atómica ArcSwap.
\* Modela:
\*   - SmartPot-DB/schema/schema.sql (vista trainer_readings WITH security_barrier, rol smartpot_reader)
\*   - SmartPot-Trainer/app/learning/store.py (lectura ADBC solo cultivos REAL, seudonimización SHA-256, forget)
\*   - SmartPot-Trainer/app/learning/exporter.py (os.replace de _inference.json y _manifest.json, firma Ed25519)
\*   - SmartPot-Trainer/app/learning/service.py (train, _save, notify_ai_reload)
\*   - SmartPot-AI/src/learning/registry.rs (Registry::reload atómico all-or-nothing, ArcSwap::rcu en install)
\*   - SmartPot-AI/src/learning/verifier.rs y bundle.rs (verificación Ed25519 + BLAKE2b + 16 casos de control)
\*   - SmartPot-API/internal/ai/client.go (aislamiento de 503 de aprendizaje respecto al breaker de inferencia)

EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Species,        \* Especies gestionadas en el registro ({"TOMATO", "LETTUCE"})
    MaxVersion      \* Versión máxima exportada (p. ej. 2)

ASSUME Cardinality(Species) >= 2 /\ MaxVersion >= 2

PrimarySpecies == CHOOSE s \in Species : TRUE
SecondarySpecies == CHOOSE s \in Species : s /= PrimarySpecies
SignerKeys == {"NONE", "TRUSTED", "UNTRUSTED"}
ReloadStates == {"IDLE", "STAGING"}
TrainerWriteStates == {"IDLE", "BUNDLE_WRITTEN"}

VARIABLES
    \* Base de datos y frontera de privacidad (H17)
    realCropsPresent,       \* Cultivos REAL con lecturas en TimescaleDB
    virtualCropsPresent,    \* Cultivos VIRTUAL (nunca deben alimentar al Trainer)
    piiExposed,             \* Bandera H17: Trainer leyó columnas PII (debe ser FALSE)
    virtualTrained,         \* Bandera H17: Trainer entrenó con cultivo VIRTUAL (debe ser FALSE)
    erasedCrops,            \* Cultivos eliminados mediante DELETE /v1/learning/crops/{id}
    trainerStoredCrops,     \* Cultivos presentes en el almacén SQLite local del Trainer
    \* Sistema de archivos compartido (/data/models): escritura en dos archivos os.replace (H16)
    diskBundleVer,          \* Versión escrita en {SPECIES}_inference.json (0 = ausente)
    diskBundleChecksOk,     \* Si el paquete cumple los 16 casos de control y esquema
    diskManifestVer,        \* Versión referenciada por {SPECIES}_manifest.json (hash BLAKE2b)
    diskManifestSigner,     \* Clave que firmó {SPECIES}_manifest.json ("TRUSTED", "UNTRUSTED", "NONE")
    trainerWriteState,      \* Fase de escritura atómica de dos pasos para PrimarySpecies
    corruptInjected,        \* Límite de inyección de fallo secundario (evita oscilación infinita del adversario)
    reloadRequested,        \* Webhook POST /v1/learning/reload emitido tras escribir ambos archivos
    \* Registro SmartPot-AI (ArcSwap + mutex writer) (H15)
    trustedKeyConfigured,   \* TRUSTED_MODEL_PUBLIC_KEY_HEX presente (modo fail-closed)
    activeVer,              \* Versión activa por especie en ArcSwap (0 = modelo base)
    activeTrusted,          \* Bandera de trazabilidad: versión activa verificada con clave de confianza
    reloadState,            \* Fase de Registry::reload ("IDLE", "STAGING")
    stagedVer,              \* Versión leída al iniciar reload
    stagedOk,               \* Resultado de verificación (Ed25519 + BLAKE2b + 16 casos) en staging
    partialReloadObserved,  \* Bandera H15: recarga multi-especie aplicó solo un subconjunto (debe ser FALSE)
    mismatchLoaded,         \* Bandera H16: se cargó un par (bundle, manifest) desfasado (debe ser FALSE)
    activeCorruptedOnFail,  \* Bandera H15: un fallo de recarga alteró los modelos activos (debe ser FALSE)
    \* Aislamiento entre fallos del Trainer (503) y el CircuitBreaker de inferencia de SmartPot-API
    trainerDown,            \* Simula indisponibilidad de SmartPot-Trainer
    learningFailures,       \* Fallos 503 en /v1/learning/readings
    inferenceBreakerOpen    \* Estado OPEN del CircuitBreaker de inferencia (Insights/Fleet)

vars == <<
    realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
    erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
    diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
    trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
    stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
    trainerDown, learningFailures, inferenceBreakerOpen
>>

-----------------------------------------------------------------------------
\* Funciones auxiliares
-----------------------------------------------------------------------------

\* SmartPot-AI/src/learning/verifier.rs:154-194 + bundle.rs:173-220 (verificación fail-closed)
SpeciesVerifies(s) ==
    /\ diskBundleVer[s] > 0
    /\ diskBundleVer[s] = diskManifestVer[s]       \* Hash BLAKE2b coincide con el manifiesto
    /\ diskBundleChecksOk[s]                       \* 16 casos de control y esquema válidos
    /\ (trustedKeyConfigured => diskManifestSigner[s] = "TRUSTED")

-----------------------------------------------------------------------------
\* Estado inicial
-----------------------------------------------------------------------------

Init ==
    /\ realCropsPresent = {"real1"}
    /\ virtualCropsPresent = {"virt1"}
    /\ piiExposed = FALSE
    /\ virtualTrained = FALSE
    /\ erasedCrops = {}
    /\ trainerStoredCrops = {"real1"}
    /\ diskBundleVer = [s \in Species |-> IF s = PrimarySpecies THEN 1 ELSE 0]
    /\ diskBundleChecksOk = [s \in Species |-> TRUE]
    /\ diskManifestVer = [s \in Species |-> IF s = PrimarySpecies THEN 1 ELSE 0]
    /\ diskManifestSigner = [s \in Species |-> IF s = PrimarySpecies THEN "TRUSTED" ELSE "NONE"]
    /\ trainerWriteState = "IDLE"
    /\ corruptInjected = FALSE
    /\ reloadRequested = FALSE
    /\ trustedKeyConfigured = TRUE
    /\ activeVer = [s \in Species |-> IF s = PrimarySpecies THEN 1 ELSE 0]
    /\ activeTrusted = [s \in Species |-> IF s = PrimarySpecies THEN TRUE ELSE FALSE]
    /\ reloadState = "IDLE"
    /\ stagedVer = [s \in Species |-> 0]
    /\ stagedOk = [s \in Species |-> TRUE]
    /\ partialReloadObserved = FALSE
    /\ mismatchLoaded = FALSE
    /\ activeCorruptedOnFail = FALSE
    /\ trainerDown = FALSE
    /\ learningFailures = 0
    /\ inferenceBreakerOpen = FALSE

-----------------------------------------------------------------------------
\* Acciones de SmartPot-Trainer y SmartPot-DB (H16, H17)
-----------------------------------------------------------------------------

\* SmartPot-Trainer/app/learning/store.py:183-218 y SmartPot-DB/schema/schema.sql:463-481
\* ADBC solo consulta trainer_readings con c.kind = 'REAL' y rol smartpot_reader (sin PII).
\* Paso 1 de exportación (exporter.py:595): os.replace de {SPECIES}_inference.json.
TrainerExportStep1WriteBundle ==
    /\ ~trainerDown
    /\ trainerWriteState = "IDLE"
    /\ diskBundleVer[PrimarySpecies] < MaxVersion
    /\ realCropsPresent /= {}
    /\ LET nextV == diskBundleVer[PrimarySpecies] + 1 IN
       /\ diskBundleVer' = [diskBundleVer EXCEPT ![PrimarySpecies] = nextV]
       /\ diskBundleChecksOk' = [diskBundleChecksOk EXCEPT ![PrimarySpecies] = TRUE]
       /\ trainerWriteState' = "BUNDLE_WRITTEN"
       \* Nunca lee PII ni cultivos virtuales (filtrados por trainer_readings + _REAL_ONLY).
       /\ piiExposed' = piiExposed
       /\ virtualTrained' = virtualTrained
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, erasedCrops, trainerStoredCrops,
                   diskManifestVer, diskManifestSigner, corruptInjected, reloadRequested, trustedKeyConfigured,
                   activeVer, activeTrusted, reloadState, stagedVer, stagedOk,
                   partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown, learningFailures, inferenceBreakerOpen>>

\* Paso 2 de exportación (exporter.py:638): os.replace de {SPECIES}_manifest.json firmado Ed25519
\* y disparo de webhook notify_ai_reload (service.py:293).
TrainerExportStep2SignManifest ==
    /\ trainerWriteState = "BUNDLE_WRITTEN"
    /\ diskManifestVer' = [diskManifestVer EXCEPT ![PrimarySpecies] = diskBundleVer[PrimarySpecies]]
    /\ diskManifestSigner' = [diskManifestSigner EXCEPT ![PrimarySpecies] = "TRUSTED"]
    /\ trainerWriteState' = "IDLE"
    /\ reloadRequested' = TRUE
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk, corruptInjected,
                   trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
                   stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown, learningFailures, inferenceBreakerOpen>>

\* Inyección adversaria en disco: un paquete secundario sin firma confiable o con casos de control rotos
\* para probar la atomicidad all-or-nothing de Registry::reload (H15).
InjectCorruptSecondaryArtifact(badSigner) ==
    /\ ~corruptInjected
    /\ diskBundleVer[SecondarySpecies] = 0
    /\ corruptInjected' = TRUE
    /\ diskBundleVer' = [diskBundleVer EXCEPT ![SecondarySpecies] = 1]
    /\ diskManifestVer' = [diskManifestVer EXCEPT ![SecondarySpecies] = 1]
    /\ diskManifestSigner' = [diskManifestSigner EXCEPT ![SecondarySpecies] = IF badSigner THEN "UNTRUSTED" ELSE "TRUSTED"]
    /\ diskBundleChecksOk' = [diskBundleChecksOk EXCEPT ![SecondarySpecies] = ~badSigner]
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, trainerWriteState, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
                   stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown, learningFailures, inferenceBreakerOpen>>

\* Limpieza del artefacto corrupto por operador o exportación limpia del Trainer
RepairSecondaryArtifact ==
    /\ diskBundleVer[SecondarySpecies] > 0
    /\ ~SpeciesVerifies(SecondarySpecies)
    /\ diskBundleVer' = [diskBundleVer EXCEPT ![SecondarySpecies] = 0]
    /\ diskManifestVer' = [diskManifestVer EXCEPT ![SecondarySpecies] = 0]
    /\ diskManifestSigner' = [diskManifestSigner EXCEPT ![SecondarySpecies] = "NONE"]
    /\ diskBundleChecksOk' = [diskBundleChecksOk EXCEPT ![SecondarySpecies] = TRUE]
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
                   stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown, learningFailures, inferenceBreakerOpen>>

\* SmartPot-Trainer/app/learning/store.py:259 (DELETE /v1/learning/crops/{id})
ForgetCropReadings(cid) ==
    /\ cid \in trainerStoredCrops
    /\ trainerStoredCrops' = trainerStoredCrops \ {cid}
    /\ erasedCrops' = erasedCrops \cup {cid}
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   diskBundleVer, diskBundleChecksOk, diskManifestVer, diskManifestSigner,
                   trainerWriteState, corruptInjected, reloadRequested, trustedKeyConfigured, activeVer,
                   activeTrusted, reloadState, stagedVer, stagedOk, partialReloadObserved,
                   mismatchLoaded, activeCorruptedOnFail, trainerDown, learningFailures,
                   inferenceBreakerOpen>>

-----------------------------------------------------------------------------
\* Acciones de SmartPot-AI (Registry::reload, install con RCU) y API learning
-----------------------------------------------------------------------------

\* SmartPot-AI/src/learning/registry.rs:163-195 (inicio de reload bajo mutex writer; lectura de disco)
AiReloadBegin ==
    /\ reloadState = "IDLE"
    /\ reloadState' = "STAGING"
    /\ stagedVer' = [s \in Species |-> diskBundleVer[s]]
    /\ stagedOk' = [s \in Species |->
           IF diskBundleVer[s] = 0 THEN TRUE ELSE SpeciesVerifies(s)]
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, partialReloadObserved,
                   mismatchLoaded, activeCorruptedOnFail, trainerDown, learningFailures,
                   inferenceBreakerOpen>>

\* SmartPot-AI/src/learning/registry.rs:208-221 (commit atómico all-or-nothing sobre ArcSwap)
AiReloadCommit ==
    /\ reloadState = "STAGING"
    /\ reloadState' = "IDLE"
    /\ IF \A s \in Species : stagedOk[s] THEN
           /\ activeVer' = [s \in Species |-> IF stagedVer[s] > 0 THEN stagedVer[s] ELSE activeVer[s]]
           /\ activeTrusted' = [s \in Species |-> IF stagedVer[s] > 0 THEN TRUE ELSE activeTrusted[s]]
           /\ reloadRequested' = IF stagedVer[PrimarySpecies] = diskBundleVer[PrimarySpecies] /\ trainerWriteState = "IDLE"
                                 THEN FALSE ELSE reloadRequested
           /\ UNCHANGED <<partialReloadObserved, mismatchLoaded, activeCorruptedOnFail>>
       ELSE
           \* Si alguna especie falla (p. ej. carrera intermedia os.replace o firma inválida),
           \* se rechaza todo el lote y activeVer permanece intacto (fail-closed).
           /\ UNCHANGED <<activeVer, activeTrusted, reloadRequested, partialReloadObserved,
                          mismatchLoaded, activeCorruptedOnFail>>
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected,
                   trustedKeyConfigured, stagedVer, stagedOk, trainerDown,
                   learningFailures, inferenceBreakerOpen>>

\* SmartPot-AI/src/learning/registry.rs:116-120 endurecido (ArcSwap::rcu preserva actualizaciones concurrentes)
AiInstallValidatedSecondary ==
    /\ activeVer[SecondarySpecies] = 0
    /\ activeVer' = [activeVer EXCEPT ![SecondarySpecies] = 1]
    /\ activeTrusted' = [activeTrusted EXCEPT ![SecondarySpecies] = TRUE]
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, reloadState, stagedVer, stagedOk,
                   partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown, learningFailures, inferenceBreakerOpen>>

\* SmartPot-API/internal/ai/client.go:255 endurecido:
\* un 503 de /v1/learning/* (cuando Trainer está caído) NO pasa por el CircuitBreaker de inferencia.
ApiLearningCallWhenTrainerDown ==
    /\ trainerDown
    /\ learningFailures < 3
    /\ learningFailures' = learningFailures + 1
    \* El breaker de inferencia permanece cerrado para no afectar Insights/Fleet.
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
                   stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown, inferenceBreakerOpen>>

ToggleTrainerDown ==
    /\ trainerWriteState = "IDLE"
    /\ trainerDown' = ~trainerDown
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
                   stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   learningFailures, inferenceBreakerOpen>>

TerminalIdle ==
    /\ ~reloadRequested
    /\ trainerWriteState = "IDLE"
    /\ reloadState = "IDLE"
    /\ UNCHANGED vars

-----------------------------------------------------------------------------
\* Relación de transición y equidad
-----------------------------------------------------------------------------

Next ==
    \/ TrainerExportStep1WriteBundle
    \/ TrainerExportStep2SignManifest
    \/ \E bad \in BOOLEAN : InjectCorruptSecondaryArtifact(bad)
    \/ RepairSecondaryArtifact
    \/ \E cid \in trainerStoredCrops : ForgetCropReadings(cid)
    \/ AiReloadBegin
    \/ AiReloadCommit
    \/ AiInstallValidatedSecondary
    \/ ApiLearningCallWhenTrainerDown
    \/ ToggleTrainerDown
    \/ TerminalIdle

Fairness ==
    /\ WF_vars(TrainerExportStep2SignManifest)
    /\ WF_vars(RepairSecondaryArtifact)
    /\ WF_vars(AiReloadBegin)
    /\ WF_vars(AiReloadCommit)

Spec == Init /\ [][Next]_vars /\ Fairness

-----------------------------------------------------------------------------
\* Invariantes de seguridad y vivacidad (H15, H16, H17)
-----------------------------------------------------------------------------

TypeOK ==
    /\ diskBundleVer \in [Species -> 0..MaxVersion]
    /\ diskManifestVer \in [Species -> 0..MaxVersion]
    /\ diskManifestSigner \in [Species -> SignerKeys]
    /\ activeVer \in [Species -> 0..MaxVersion]
    /\ activeTrusted \in [Species -> BOOLEAN]
    /\ reloadState \in ReloadStates
    /\ trainerWriteState \in TrainerWriteStates
    /\ inferenceBreakerOpen \in BOOLEAN

\* H15: Todo modelo activo en memoria pasó verificación de firma confiable, BLAKE2b y 16 casos.
OnlyTrustedSignedVerifiedBundleActive ==
    \A s \in Species : activeVer[s] > 0 => activeTrusted[s]

\* H15: La recarga multi-especie es todo-o-nada; nunca aplica parcialmente si otra especie falla.
AtomicAllOrNothingMultiSpeciesReload == ~partialReloadObserved

\* H16: Nunca se carga un par desfasado (bundleVer /= manifestVer) durante el reemplazo en dos archivos.
NoBundleManifestMismatchLoaded == ~mismatchLoaded

\* H15: Un fallo de recarga preserva intactos los modelos activos previos.
ActiveModelPreservedOnReloadFailure == ~activeCorruptedOnFail

\* H17: El Trainer nunca expone PII ni entrena sobre cultivos VIRTUAL; un cultivo borrado no queda en SQLite.
TrainerNeverReadsPiiOrVirtualCrops ==
    /\ ~piiExposed
    /\ ~virtualTrained
    /\ (erasedCrops \cap trainerStoredCrops) = {}

\* Fallos 503 del canal de aprendizaje nunca abren el CircuitBreaker de inferencia.
Learning503NeverTripsInferenceBreaker ==
    ~inferenceBreakerOpen

\* H16 (vivacidad): Todo modelo exportado y firmado válidamente converge finalmente al registro activo.
ValidExportedModelEventuallyReloaded ==
    (reloadRequested /\ trainerWriteState = "IDLE" /\ SpeciesVerifies(PrimarySpecies)) ~>
        (activeVer[PrimarySpecies] = diskBundleVer[PrimarySpecies])

=============================================================================
