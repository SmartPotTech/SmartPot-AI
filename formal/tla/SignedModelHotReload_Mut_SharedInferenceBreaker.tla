------------- MODULE SignedModelHotReload_Mut_SharedInferenceBreaker -------------
\* Mutación negativa (reproduce el bug real en SmartPot-API/internal/ai/client.go:255):
\* /v1/learning/readings usa el mismo CircuitBreaker que Insights/Fleet, de modo que 503 del Trainer
\* abren el breaker e interrumpen la inferencia saludable de SmartPot-AI.

EXTENDS SignedModelHotReload

ApiLearningTripsInferenceBreaker ==
    /\ trainerDown
    /\ learningFailures < 3
    /\ learningFailures' = learningFailures + 1
    /\ inferenceBreakerOpen' = (learningFailures + 1 >= 2)
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, reloadState, stagedVer,
                   stagedOk, partialReloadObserved, mismatchLoaded, activeCorruptedOnFail,
                   trainerDown>>

NextMut ==
    \/ ToggleTrainerDown
    \/ ApiLearningTripsInferenceBreaker
    \/ TerminalIdle

SpecMut == Init /\ [][NextMut]_vars

=============================================================================
