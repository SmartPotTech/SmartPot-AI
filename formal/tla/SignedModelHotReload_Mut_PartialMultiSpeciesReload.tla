------------- MODULE SignedModelHotReload_Mut_PartialMultiSpeciesReload -------------
\* Mutación negativa (H15): aplica las especies válidas aunque otra especie haya fallado en la misma recarga,
\* violando la atomicidad todo-o-nada de Registry::reload.

EXTENDS SignedModelHotReload

AiReloadCommitPartial ==
    /\ reloadState = "STAGING"
    /\ reloadState' = "IDLE"
    /\ LET anyFailed == \E s \in Species : ~stagedOk[s]
           anySucceeded == \E s \in Species : stagedOk[s] /\ stagedVer[s] > activeVer[s]
       IN
       /\ activeVer' = [s \in Species |-> IF stagedOk[s] /\ stagedVer[s] > 0 THEN stagedVer[s] ELSE activeVer[s]]
       /\ partialReloadObserved' = (partialReloadObserved \/ (anyFailed /\ anySucceeded))
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeTrusted, stagedVer, stagedOk,
                   mismatchLoaded, activeCorruptedOnFail, trainerDown, learningFailures,
                   inferenceBreakerOpen>>

NextMut ==
    \/ TrainerExportStep1WriteBundle
    \/ TrainerExportStep2SignManifest
    \/ \E bad \in BOOLEAN : InjectCorruptSecondaryArtifact(bad)
    \/ AiReloadBegin
    \/ AiReloadCommitPartial
    \/ TerminalIdle

SpecMut == Init /\ [][NextMut]_vars

=============================================================================
