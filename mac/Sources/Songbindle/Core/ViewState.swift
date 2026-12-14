import SwiftUI

/// ViewState is SwiftUI's @ViewState without the macro. In recent SDKs @ViewState is a
/// macro whose plugin ships only with Xcode, so a build with the Command Line
/// Tools alone (swift build) cannot use it. This wrapper keeps a State inside
/// and behaves the same: `$x` is a Binding. With Xcode installed it can be
/// replaced by @ViewState everywhere.
@propertyWrapper
struct ViewState<Value>: DynamicProperty {
    private let storage: State<Value>

    init(wrappedValue: Value) { storage = State(initialValue: wrappedValue) }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}
