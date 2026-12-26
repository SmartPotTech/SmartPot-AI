---------------------- MODULE SignedModelHotReload_Trace ----------------------
\* Validación de trazas reales (NDJSON) emitidas por SmartPot-AI y SmartPot-Trainer
\* contra la especificación SignedModelHotReload.

EXTENDS SignedModelHotReload, Sequences, Json, IOUtils

VARIABLE l

traceVars == <<vars, l>>

Trace == ndJsonDeserialize(IOEnv.JSON)

TraceInit ==
    /\ Init
    /\ l = 1

StepMatches(ev) ==
    CASE ev.action = "TrainerExportStep1WriteBundle" ->
            /\ TrainerExportStep1WriteBundle
            /\ trainerWriteState' = "BUNDLE_WRITTEN"
      [] ev.action = "TrainerExportStep2SignManifest" ->
            /\ TrainerExportStep2SignManifest
            /\ trainerWriteState' = "IDLE"
      [] ev.action = "InjectCorruptSecondaryArtifact" ->
            /\ InjectCorruptSecondaryArtifact(ev.badSigner)
      [] ev.action = "RepairSecondaryArtifact" ->
            /\ RepairSecondaryArtifact
      [] ev.action = "ForgetCropReadings" ->
            /\ ForgetCropReadings(ev.crop)
            /\ ev.crop \notin trainerStoredCrops'
      [] ev.action = "AiReloadBegin" ->
            /\ AiReloadBegin
            /\ reloadState' = "STAGING"
      [] ev.action = "AiReloadCommit" ->
            /\ AiReloadCommit
            /\ reloadState' = "IDLE"
            /\ activeVer'[PrimarySpecies] = ev.activePrimaryVer
      [] ev.action = "AiInstallValidatedSecondary" ->
            /\ AiInstallValidatedSecondary
            /\ activeVer'[SecondarySpecies] = 1
      [] ev.action = "ToggleTrainerDown" ->
            /\ ToggleTrainerDown
      [] ev.action = "ApiLearningCallWhenTrainerDown" ->
            /\ ApiLearningCallWhenTrainerDown
            /\ ~inferenceBreakerOpen'
      [] OTHER -> FALSE

TraceStep ==
    /\ l <= Len(Trace)
    /\ StepMatches(Trace[l])
    /\ l' = l + 1

TraceDone ==
    /\ l > Len(Trace)
    /\ UNCHANGED traceVars

TraceNext == TraceStep \/ TraceDone

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

=============================================================================
