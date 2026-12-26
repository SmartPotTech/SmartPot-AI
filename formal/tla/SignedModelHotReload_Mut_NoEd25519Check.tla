------------------ MODULE SignedModelHotReload_Mut_NoEd25519Check ------------------
\* Mutación negativa (H15): omite la verificación de firma Ed25519 con clave de confianza,
\* permitiendo activar un paquete firmado por una clave no confiable.

EXTENDS SignedModelHotReload

AiReloadBeginNoSig ==
    /\ reloadState = "IDLE"
    /\ reloadState' = "STAGING"
    /\ stagedVer' = [s \in Species |-> diskBundleVer[s]]
    \* Error inyectado: acepta cualquier firmante si los hashes coinciden.
    /\ stagedOk' = [s \in Species |->
           IF diskBundleVer[s] = 0 THEN TRUE ELSE (diskBundleVer[s] = diskManifestVer[s])]
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, activeVer, activeTrusted, partialReloadObserved,
                   mismatchLoaded, activeCorruptedOnFail, trainerDown, learningFailures,
                   inferenceBreakerOpen>>

AiReloadCommitNoSig ==
    /\ reloadState = "STAGING"
    /\ reloadState' = "IDLE"
    /\ IF \A s \in Species : stagedOk[s] THEN
           /\ activeVer' = [s \in Species |-> IF stagedVer[s] > 0 THEN stagedVer[s] ELSE activeVer[s]]
           /\ activeTrusted' = [s \in Species |->
                  IF stagedVer[s] > 0 THEN (diskManifestSigner[s] = "TRUSTED") ELSE activeTrusted[s]]
       ELSE
           UNCHANGED <<activeVer, activeTrusted>>
    /\ UNCHANGED <<realCropsPresent, virtualCropsPresent, piiExposed, virtualTrained,
                   erasedCrops, trainerStoredCrops, diskBundleVer, diskBundleChecksOk,
                   diskManifestVer, diskManifestSigner, trainerWriteState, corruptInjected, reloadRequested,
                   trustedKeyConfigured, stagedVer, stagedOk, partialReloadObserved,
                   mismatchLoaded, activeCorruptedOnFail, trainerDown, learningFailures,
                   inferenceBreakerOpen>>

NextMut ==
    \/ \E bad \in BOOLEAN : InjectCorruptSecondaryArtifact(bad)
    \/ AiReloadBeginNoSig
    \/ AiReloadCommitNoSig
    \/ TerminalIdle

SpecMut == Init /\ [][NextMut]_vars

=============================================================================
