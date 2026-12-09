import Foundation

/// Returns the body of `url`, or throws `OpenVSXError`. The seam tests replace.
public typealias OpenVSXFetch = @Sendable (_ url: URL, _ maxBytes: Int) async throws -> Data

public enum OpenVSXHTTP {
  static let host = "open-vsx.org"

  /// The production fetch: 10 s timeout, body capped at `maxBytes`, redirects only within https
  /// open-vsx.org.
  public static func fetch(
    configuration: URLSessionConfiguration = .ephemeral
  ) -> OpenVSXFetch {
    { url, maxBytes in
      var request = URLRequest(url: url)
      request.timeoutInterval = 10
      let session = URLSession(
        configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }
      do {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw OpenVSXError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
          throw OpenVSXError.badStatus(http.statusCode)
        }
        guard http.expectedContentLength <= Int64(maxBytes) else { throw OpenVSXError.tooLarge }
        var data = Data()
        for try await byte in bytes {
          data.append(byte)
          guard data.count <= maxBytes else { throw OpenVSXError.tooLarge }
        }
        return data
      } catch let error as OpenVSXError {
        throw error
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch {
        throw OpenVSXError.network
      }
    }
  }

  /// A refused redirect returns the 3xx response itself, which the caller reports as `badStatus`.
  private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      completionHandler(OpenVSXHTTP.allowsRedirect(to: request.url) ? request : nil)
    }
  }

  static func allowsRedirect(to url: URL?) -> Bool {
    url?.scheme == "https" && url?.host?.lowercased() == host && url?.port == nil
  }
}
