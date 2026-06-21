//
//  HTTPTrackerClient.swift
//  TorrentKit — Trackers
//
//  HTTP(S) tracker announce over `URLSession` (async). Builds the announce URL
//  with raw-byte percent-encoded `info_hash`/`peer_id`, always `compact=1`, and
//  parses the bencoded response (BEP-3 + BEP-23).
//

import Foundation

/// An HTTP(S) tracker client.
struct HTTPTrackerClient: TrackerClient {
    let announceURL: String
    let userAgent: String
    let session: URLSession

    init(announceURL: String, userAgent: String = "TorrentKit/0.1", session: URLSession = .shared) {
        self.announceURL = announceURL
        self.userAgent = userAgent
        self.session = session
    }

    func announce(_ request: AnnounceRequest) async throws -> AnnounceResponse {
        guard var components = URLComponents(string: announceURL) else {
            throw TrackerError.invalidURL(announceURL)
        }
        // info_hash and peer_id must be raw-byte percent-encoded; URLComponents
        // would re-encode/UTF-8-mangle them, so we assemble the query string by
        // hand and assign it as a *percent-encoded* query.
        var query = components.percentEncodedQuery.map { $0 + "&" } ?? ""
        query += "info_hash=" + TrackerCodec.percentEncode(bytes: request.infoHash.bytes)
        query += "&peer_id=" + TrackerCodec.percentEncode(bytes: request.peerID.bytes)
        query += "&port=\(request.port)"
        query += "&uploaded=\(request.uploaded)"
        query += "&downloaded=\(request.downloaded)"
        query += "&left=\(request.left)"
        query += "&compact=1"
        query += "&numwant=\(request.numWant)"
        query += "&key=\(request.key)"
        if let event = request.event.httpValue {
            query += "&event=\(event)"
        }
        components.percentEncodedQuery = query

        guard let url = components.url else {
            throw TrackerError.invalidURL(announceURL)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.timeoutInterval = 30

        let data: Data
        do {
            let (responseData, response) = try await session.data(for: urlRequest)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw TrackerError.transport("HTTP \(http.statusCode)")
            }
            data = responseData
        } catch let error as TrackerError {
            throw error
        } catch {
            throw TrackerError.transport(error.localizedDescription)
        }

        let response = try TrackerCodec.parseHTTPResponse(Array(data))
        if let failure = response.failure {
            throw TrackerError.trackerFailure(failure)
        }
        return response
    }
}
