// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation

/// The root state model for the A2UI system.
/// Manages the collection of active surfaces.
/// Mirrors WebCore `SurfaceGroupModel`.
public final class SurfaceGroupModel {

    private var surfaces: [String: SurfaceModel] = [:]
    /// Tracks per-surface subscriptions (action + error) so we can unsubscribe on deletion.
    private var surfaceSubscriptions: [String: [Subscription]] = [:]
    /// v1.0: correlates a pending `actionId` (from an action with `wantResponse`)
    /// to the surface that issued it, so an `actionResponse` routes back to exactly
    /// that surface instead of being broadcast.
    private var pendingActionSurface: [String: String] = [:]

    private let _onSurfaceCreated = EventEmitter<SurfaceModel>()
    private let _onSurfaceDeleted = EventEmitter<String>()
    private let _onAction = EventEmitter<A2uiClientAction>()
    /// v1.0: fires when a `functionResponse` needs to be sent to the server.
    private let _onFunctionResponse = EventEmitter<A2uiFunctionResponse>()
    /// v1.0: fires when a client `error` needs to be sent to the server — aggregated
    /// from every surface plus standalone function-call errors.
    private let _onError = EventEmitter<A2uiClientError>()

    /// Fires when a new surface is added.
    /// Mirrors WebCore `onSurfaceCreated: EventSource<SurfaceModel>`.
    public var onSurfaceCreated: some EventSource<SurfaceModel> { _onSurfaceCreated }

    /// Fires when a surface is removed.
    /// Mirrors WebCore `onSurfaceDeleted: EventSource<string>`.
    public var onSurfaceDeleted: some EventSource<String> { _onSurfaceDeleted }

    /// Fires when an action is dispatched from ANY surface in the group.
    /// Mirrors WebCore `onAction: EventSource<A2uiClientAction>`.
    public var onAction: some EventSource<A2uiClientAction> { _onAction }

    /// v1.0: fires when a function response needs to be sent to the server.
    public var onFunctionResponse: some EventSource<A2uiFunctionResponse> { _onFunctionResponse }

    /// v1.0: fires when a client error (surface validation error or function-call
    /// error) needs to be sent to the server.
    public var onError: some EventSource<A2uiClientError> { _onError }

    public init() {}

    /// Adds a surface to the group.
    /// Ignores if a surface with the same ID already exists (mirrors WebCore: console.warn + return).
    public func addSurface(_ surface: SurfaceModel) {
        guard surfaces[surface.id] == nil else {
            print("A2UI: Surface with id '\(surface.id)' already exists. Ignoring.")
            return
        }

        surfaces[surface.id] = surface

        // Subscribe to surface actions and propagate; record pending actionIds so a
        // later `actionResponse` can be routed back to this surface.
        let actionSub = surface.onAction.subscribe { [weak self] action in
            guard let self else { return }
            if action.wantResponse, let actionId = action.actionId {
                self.pendingActionSurface[actionId] = action.surfaceId
            }
            self._onAction.emit(action)
        }
        // Propagate surface errors to the group-level error stream for transport.
        let errorSub = surface.onError.subscribe { [weak self] error in
            self?._onError.emit(error)
        }
        surfaceSubscriptions[surface.id] = [actionSub, errorSub]

        _onSurfaceCreated.emit(surface)
    }

    /// Removes a surface from the group by its ID.
    /// Unsubscribes from the surface's emitters, then disposes of the surface.
    public func deleteSurface(_ id: String) {
        guard let surface = surfaces[id] else { return }

        // Unsubscribe before dispose so stale events don't propagate
        surfaceSubscriptions[id]?.forEach { $0.unsubscribe() }
        surfaceSubscriptions.removeValue(forKey: id)
        // Drop any pending action correlations for this surface.
        pendingActionSurface = pendingActionSurface.filter { $0.value != id }

        surfaces.removeValue(forKey: id)
        surface.dispose()
        _onSurfaceDeleted.emit(id)
    }

    /// Retrieves a surface by its ID.
    public func getSurface(_ id: String) -> SurfaceModel? {
        surfaces[id]
    }

    /// Returns a read-only view of all active surfaces.
    /// Mirrors WebCore `surfacesMap: ReadonlyMap`.
    public var surfacesMap: [String: SurfaceModel] {
        surfaces
    }

    /// v1.0: Emits a function response event (from `processCallFunction`).
    internal func emitFunctionResponse(_ response: A2uiFunctionResponse) {
        _onFunctionResponse.emit(response)
    }

    /// v1.0: Emits a standalone client error (e.g. a function-call error not tied
    /// to a surface). Surface-scoped errors reach `onError` via each surface.
    internal func emitError(_ error: A2uiClientError) {
        _onError.emit(error)
    }

    /// v1.0: Routes an `actionResponse` to the surface that issued the originating
    /// action (matched by `actionId`). Returns `true` if a matching pending action
    /// was found and delivered. Unmatched responses are dropped (not broadcast).
    @discardableResult
    internal func routeActionResponse(_ payload: ActionResponsePayload) -> Bool {
        guard let surfaceId = pendingActionSurface.removeValue(forKey: payload.actionId),
              let surface = surfaces[surfaceId] else {
            return false
        }
        surface.deliverActionResponse(payload)
        return true
    }

    /// Disposes of the group and all its surfaces.
    public func dispose() {
        for id in Array(surfaces.keys) {
            deleteSurface(id)
        }
        pendingActionSurface.removeAll()
        _onSurfaceCreated.dispose()
        _onSurfaceDeleted.dispose()
        _onAction.dispose()
        _onFunctionResponse.dispose()
        _onError.dispose()
    }
}
