// Two controlled sites in the test child. The register at the second
// marker matches the Boolean store in Skydive's arm64 orb renderer.
.text
.p2align 2
.globl _fixtureMaterialUpdate
_fixtureMaterialUpdate:
    nop
    ret
.globl _fixtureDisplay
_fixtureDisplay:
    mov w8, w0
.globl _fixtureSpeakingStore
_fixtureSpeakingStore:
    nop
    ret
