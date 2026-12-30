// Record only the previous preflight to detect transitions. Never use a past
// result to authorize an action or to request an additional permission.
struct FocusAccess {
    private var previous: UInt8?
    mutating func changed(ax: Bool, listen: Bool) -> Bool {
        let flags: UInt8 = (ax ? 1 : 0) | (listen ? 2 : 0)
        defer { previous = flags }
        return previous != flags
    }
}

// AX error placeholders are filtered by the caller. Do not treat a disabled
// text view or an explicit read-only web field as an editor.
func classifyEditor(role: String?, subrole: String?, enabled: Bool?, editable: Bool?, ancestor: Bool) -> CoverFocus {
    if enabled == false || editable == false { return .inactive }
    if editable == true || ancestor { return .editing }
    if let subrole, ["AXSearchField", "AXSecureTextField"].contains(subrole) { return .editing }
    guard let role else { return .unknown }
    return ["AXTextField","AXTextArea","AXSearchField","AXSecureTextField","AXComboBox"].contains(role)
        ? .editing : .inactive
}
