import SwiftUI

struct SecondsStepperRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = "秒"
    var step = 1.0
    var wholeNumbers = false
    var draftInput: Binding<String?>? = nil

    @NativeState private var input: String?
    @NativeFocus private var editing: Bool

    private static var format: FloatingPointFormatStyle<Double> { .number.grouping(.never) }

    private static func parse(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let wholeInput = NSRange(location: 0, length: text.utf16.count)
        var consumed = wholeInput
        var result: AnyObject?
        do {
            try formatter.getObjectValue(&result, for: text, range: &consumed)
        } catch {
            return nil
        }
        guard consumed == wholeInput else { return nil }
        return (result as? NSNumber)?.doubleValue
    }

    static func isValid(_ text: String, in range: ClosedRange<Double>) -> Bool {
        parse(text).map(range.contains) ?? false
    }

    private var currentInput: String? {
        get { if let draftInput { draftInput.wrappedValue } else { input } }
        nonmutating set {
            if let draftInput { draftInput.wrappedValue = newValue }
            else { input = newValue }
        }
    }

    private var inputBinding: Binding<String> {
        Binding {
            currentInput ?? value.formatted(Self.format)
        } set: { text in
            currentInput = text
            if draftInput != nil, let number = parsed(text) { value = number }
        }
    }

    private var stepValue: Binding<Double> {
        Binding {
            value
        } set: { number in
            currentInput = nil
            value = number
        }
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: inputBinding)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 72)
                    .focused($editing)
                    .onSubmit(commitInput)
                    .accessibilityHint(rangeMessage)
                Text(unit)
                    .foregroundStyle(.secondary)
                Stepper(title, value: stepValue, in: range, step: step)
                    .labelsHidden()
                    .controlSize(.small)
            }
        }
        .onChange(of: editing) { if !editing { commitInput() } }
        .onChange(of: value) {
            if let currentInput, parsed(currentInput) != value { self.currentInput = nil }
        }
        if let currentInput, parsed(currentInput) == nil {
            Label(rangeMessage, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func parsed(_ text: String) -> Double? {
        guard let number = Self.parse(text), range.contains(number),
              !wholeNumbers || number.rounded() == number else { return nil }
        return number
    }

    private func commitInput() {
        guard let currentInput, let number = parsed(currentInput) else { return }
        self.currentInput = nil
        value = number
    }

    private var rangeMessage: String {
        "请输入 \(range.lowerBound.formatted(Self.format))–\(range.upperBound.formatted(Self.format)) \(unit)\(wholeNumbers ? "的整数" : "")。"
    }
}
