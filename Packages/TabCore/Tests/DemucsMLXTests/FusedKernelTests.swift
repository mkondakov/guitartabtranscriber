import Testing
@testable import DemucsMLX

@Suite struct FusedKernelTests {
    private func name(_ size: Int, ndim: Int = 1, dtype: String = "float32") -> String {
        FusedKernel.variantName("k", inputs: [(100, 3, "float32"), (size, ndim, dtype)])
    }

    /// MLX generates different source on either side of 8 elements, so the names must differ too.
    @Test func smallAndLargeInputsGetDifferentNames() {
        #expect(name(6) != name(12))
        #expect(name(7) != name(8))
    }

    @Test func sameSourceSharesOneName() {
        #expect(name(12) == name(384))
        #expect(name(1) == name(6))
    }

    @Test func dtypeAndScalarsAreDistinguished() {
        #expect(name(12) != name(12, dtype: "float16"))
        #expect(name(1, ndim: 0) != name(1))
    }

    @Test func namesAreValidMetalIdentifiers() {
        #expect(name(6, dtype: ".float32").wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil)
    }
}
