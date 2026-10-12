import AppKit
import IbudoAppShell

extension IbudoRuntime {
  func installUploadActivity() {
    let owner = UploadActivityOwner(store: activityEventStore, trace: runtimeTraceRecorder,
      notifications: .shared,
      resultIsVisible: { [weak self] picker, batch in
        self?.uploadPickerCoordinator?.resultIsVisible(pickerID: picker, batchID: batch) == true
      },
      reveal: { [weak self] picker, batch, attempt in
        self?.uploadPickerCoordinator?.reveal(pickerID: picker, batchID: batch, attemptID: attempt) == true
      },
      revealActivity: { [weak self] windowID, eventID in
        self?.revealUploadActivity(windowID: windowID, eventID: eventID) == true
      })
    uploadActivityOwner = owner
    owner.bindNotifications()
  }

  func revealUploadActivity(windowID: String?, eventID: String) -> Bool {
    let windows = imagePasteWindows.allObjects.filter { candidate in
      NSApp.windows.contains { $0 === candidate }
    }
    guard let window = windows.first(where: { String($0.windowNumber) == windowID })
      ?? windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return false }
    NSApp.activate()
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    let id = String(window.windowNumber)
    imagePasteActivityPanel(windowID: id).revealEvent(id: eventID)
    imagePasteOwner?.presentation.activityEvent[id] = ImagePasteActivityRequest(eventID: eventID)
    return true
  }
}
