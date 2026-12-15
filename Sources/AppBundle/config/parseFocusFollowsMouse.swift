private let focusFollowsMouseParserTable: [String: any ParserProtocol<FocusFollowsMouse>] = [
    "enabled": Parser(\.enabled, parseBool),
    "mode": Parser(\.mode, parseFocusFollowsMouseMode),
]

private func parseFocusFollowsMouseMode(_ raw: OrderedJson, _ backtrace: ConfigBacktrace) -> ResOrConfigParseDiagnostic<FocusFollowsMouseMode> {
    parseString(raw, backtrace).flatMap {
        FocusFollowsMouseMode(rawValue: $0)
            .toResult(.init(backtrace, "Can't parse focus-follows-mouse mode '\($0)'. Possible values: window|monitor"))
    }
}

func parseFocusFollowsMouse(_ rawConfig: OrderedJson, _ backtrace: ConfigBacktrace, _ c: inout ConfigParserContext) -> FocusFollowsMouse {
    parseNonEmptyTable(rawConfig, FocusFollowsMouse(), focusFollowsMouseParserTable, backtrace, &c)
}
