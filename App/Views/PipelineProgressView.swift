import Pipeline
import SwiftUI

struct PipelineProgressView: View {
    @Environment(TranscriptionViewModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            ForEach(model.stages) { stage in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        icon(for: stage)
                        Text(stage.title).font(.caption)
                        if let seconds = model.result?.stageDurations[stage] {
                            Text(String(format: "%.1fs", seconds)).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    ProgressView(value: model.stageProgress[stage] ?? 0)
                        .progressViewStyle(.linear)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private func icon(for stage: PipelineStage) -> some View {
        let progress = model.stageProgress[stage] ?? 0
        if progress >= 1 {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if model.currentStage == stage {
            ProgressView().controlSize(.mini)
        } else {
            Image(systemName: "circle").foregroundStyle(.secondary)
        }
    }
}
