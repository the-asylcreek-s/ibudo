import IbudoCore

struct DiffRendererContentNormalizer {
  let budgets: DiffRendererBridgeBudgets

  func normalized(_ document: DiffDocument) throws -> DiffDocument {
    DiffDocument(
      documentID: document.documentID,
      sourceKey: document.sourceKey,
      generation: document.generation,
      files: document.files,
      summary: document.summary,
      renderPolicy: budgets.renderPolicy,
      capabilities: document.capabilities,
      fileRail: document.fileRail,
      changesPane: document.changesPane
    )
  }
}
