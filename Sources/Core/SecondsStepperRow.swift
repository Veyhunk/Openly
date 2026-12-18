import SwiftUI

struct SecondsStepperRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    private var boundedValue: Binding<Double> {
        Binding {
            value
        } set: { newValue in
            guard newValue.isFinite else { return }
            value = min(max(newValue, range.lowerBound), range.upperBound)
        }
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: boundedValue, format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 72)
                Text("秒")
                    .foregroundStyle(.secondary)
                Stepper(title, value: boundedValue, in: range)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
    }
}
