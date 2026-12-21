import Foundation
import MLX

/// A custom Metal kernel that registers each generated variant with MLX under its own name.
///
/// MLX generates the kernel's signature from the inputs: the address space depends on the element
/// count (`constant` below 8 elements, `device` otherwise) and the type on the dtype. It caches the
/// compiled pipeline by *name* only, and when the source under a name changes it releases the old
/// pipeline straight away. Command buffers don't retain pipelines, so the GPU may still be using it:
/// Metal API validation aborts, and without validation it's a use-after-free. HT-Demucs hits this
/// in GroupNorm, which runs with 6 channels in one layer and 12 or more in the next.
final class FusedKernel: @unchecked Sendable {
    /// `max_constant_array_size` in MLX's `custom_kernel.cpp`.
    static let maxConstantArraySize = 8

    private let name: String
    private let inputNames: [String]
    private let outputNames: [String]
    private let source: String
    private let header: String
    private let lock = NSLock()
    private var variants: [String: MLXFast.MLXFastKernel] = [:]

    init(name: String, inputNames: [String], outputNames: [String], source: String, header: String = "") {
        self.name = name
        self.inputNames = inputNames
        self.outputNames = outputNames
        self.source = source
        self.header = header
    }

    func callAsFunction(
        _ inputs: [MLXArray],
        template: [(String, any KernelTemplateArg)],
        grid: (Int, Int, Int),
        threadGroup: (Int, Int, Int),
        outputShapes: [[Int]],
        outputDTypes: [DType]
    ) -> [MLXArray] {
        let variant = Self.variantName(name, inputs: inputs.map { ($0.size, $0.ndim, "\($0.dtype)") })
        return kernel(variant)(
            inputs, template: template, grid: grid, threadGroup: threadGroup,
            outputShapes: outputShapes, outputDTypes: outputDTypes)
    }

    /// Everything about the inputs that changes the source MLX generates, as an identifier suffix.
    static func variantName(_ name: String, inputs: [(size: Int, ndim: Int, dtype: String)]) -> String {
        inputs.reduce(name) { result, input in
            let space = input.size < maxConstantArraySize ? "c" : "d"
            return result + "_" + space + (input.ndim == 0 ? "0" : "") + input.dtype.filter { $0.isLetter || $0.isNumber }
        }
    }

    private func kernel(_ variant: String) -> MLXFast.MLXFastKernel {
        lock.withLock {
            if let kernel = variants[variant] { return kernel }
            let kernel = MLXFast.metalKernel(
                name: variant, inputNames: inputNames, outputNames: outputNames, source: source, header: header)
            variants[variant] = kernel
            return kernel
        }
    }
}
