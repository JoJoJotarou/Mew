import Testing

func expectOK<E: Error & Equatable>(
    _ result: Result<Void, E>,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    switch result {
    case .success:
        break
    case .failure(let error):
        Issue.record("Expected success, got failure: \(error)", sourceLocation: sourceLocation)
    }
}

func expectFailure<E: Error & Equatable>(
    _ result: Result<Void, E>,
    _ expected: E,
    sourceLocation: SourceLocation = #_sourceLocation
) {
    switch result {
    case .success:
        Issue.record("Expected failure \(expected), got success", sourceLocation: sourceLocation)
    case .failure(let actual):
        #expect(actual == expected, sourceLocation: sourceLocation)
    }
}
