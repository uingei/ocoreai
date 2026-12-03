// Copyright © 2026 uingei@163.com.
// Licensed under MIT.
/// Approval.swift. The approval reference shape (codex baseline; semantics aligned, never copied line by line).
///
/// Upstream anchors:
/// - `codex-rs/protocol/src/protocol.rs:984` `AskForApproval`
///   (on-request / untrusted / granular / never)
///   → ocoreai takes three tiers: `.interactive` (≈ on-request: ask only for high-risk),
///   `.auto` (≈ codex's sandbox-allow surface: no asking, straight pass), and `.never`
///   (≈ never: no asking, immediate denial by `reason:`, the reason travels back to the model
///   to reroute). `untrusted` / `granular` depend on codex's subprocess sandbox and
///   fine-grained policy surface; ocoreai has no such execution surface, so they are not invented locally.
/// - `codex-rs/protocol/src/protocol.rs:4053` `ReviewDecision`
///   (Approved / ApprovedForSession / Denied{rejection} / Abort)
///   → ocoreai: `.approved` / `.approvedForSession` / `.denied(reason:)`.
/// `Abort` is a session-level user action (UI Escape carries it), not a broker decision;
/// persistent execpolicy rules are a later task, not pre-built.
/// - `codex-rs/tui/src/history_cell/approvals.rs`
///   (pending presentation: tool name + snippet; three decision buttons) → ChatView banner (UI layer).
/// - `codex-rs/core/src/tools/sandboxing.rs:40`
///   (`ApprovalStore`; session-cache semantics at `:69`: "future requests touching any subset
///   can also skip prompting") and `with_cached_approval` (`:70`; `ApprovedForSession` caches by
///   **action identity** key, see `core/src/tools/approvals.rs:233` `cache_keys()` →
///   `ApprovalCacheKey::ExecCommand(UnifiedExecApprovalKey)`, type defined at
///   `core/src/tools/runtimes/unified_exec.rs:91`)
///   → `ApprovalBroker.sessionApprovedKeys` (tool+arguments identity key).
/// - `codex-rs/tui/src/text_formatting.rs:89` `truncate_text`
///   (>max graphemes → cut max-3 + "...") → `ApprovalCore.snippet` is isomorphic verbatim.
///
/// Call chain (the one chokepoint):
///   `ToolRegistry.call` PreToolUse `.ask(verdict)`
///     → `ApprovalBroker.request` (policy verdict / cache hit / pending suspension)
///       → UI (`ApprovalBanner`) resolve → the same call continues, or `ToolError.denied`.
/// With no broker injected, `.ask` stays a hard refusal (regression protection: ToolHookTests).
import Foundation

// MARK: - Policy (codex AskForApproval tiers)

/// Pre-tool approval policy. Aligned with codex `AskForApproval` (`protocol.rs:984`) plus the
/// sandbox-allow surface (ocoreai has no sandbox permission edge, so it joins the policy axis):
/// - `.interactive` ≈ codex on-request: ask only for high-risk (default)
/// - `.auto` ≈ codex's sandbox-allow surface (e.g. workspace-write): no asking, straight pass
/// - `.never` ≈ codex Never: no asking, straight refusal (the reason travels back to the model to reroute)
/// codex `untrusted`/`granular` depend on the subprocess sandbox and fine-grained rule surfaces; ocoreai has no such execution surface, so they are not constructed.
public enum ApprovalPolicy: String, Sendable, Equatable, CaseIterable, Codable {
    case interactive
    case auto
    case never
}

// MARK: - Decision (codex ReviewDecision semantics)

/// The user's verdict on one high-risk call. Aligned with codex `ReviewDecision`
/// (`protocol.rs:4583`): `Approved` / `ApprovedForSession` / `Denied{rejection}`.
public enum ApprovalDecision: Sendable, Equatable {
    /// Pass this call.
    case approved
    /// Auto-pass the **same action (tool + payload)** within this session (codex
    /// ApprovedForSession caches by the `UnifiedExecApprovalKey` action identity key, not every
    /// payload of the same tool).
    case approvedForSession
    /// Refuse; the reason enters `ToolError.denied` verbatim and travels back to the model to reroute.
    case denied(reason: String)
}

// MARK: - Pending row (codex approvals.rs presentation DTO)

/// One suspended approval request (for UI display and resolve).
public struct PendingApproval: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let toolName: String
    public let arguments: String
    public let snippet: String
    public let reason: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        toolName: String,
        arguments: String,
        snippet: String,
        reason: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.toolName = toolName
        self.arguments = arguments
        self.snippet = snippet
        self.reason = reason
        self.createdAt = createdAt
    }
}

// MARK: - Broker (actor: suspend/wake across await)

/// Approval broker: policy verdict + session cache + pending suspension.
///
/// `ApprovalCore.snippet` is pure and testable without the actor.
public actor ApprovalBroker {
    public private(set) var policy: ApprovalPolicy
    private var pendingByID:
        [UUID: (
            row: PendingApproval,
            continuation: CheckedContinuation<
                ApprovalDecision, Never
            >
        )] = [:]
    private var sessionApprovedKeys: Set<String> = []

    /// Session approval-cache size (read-only assertion surface; must be 0 after `cancelAll()`).
    public var sessionApprovalCount: Int { sessionApprovedKeys.count }

    /// UI observers (pending publish / resolved clearing). @MainActor isolation is guaranteed by the UI side.
    private var onPending: (@MainActor (PendingApproval) async -> Void)?
    private var onResolved: (@MainActor (PendingApproval, ApprovalDecision) async -> Void)?

    public init(policy: ApprovalPolicy = .interactive) {
        self.policy = policy
    }

    /// Changes the policy at runtime (Settings side). Requests already suspended are unaffected.
    public func setPolicy(_ new: ApprovalPolicy) {
        policy = new
    }

    public func setOnPending(_ observer: (@MainActor (PendingApproval) async -> Void)?) {
        onPending = observer
    }

    public func setOnResolved(
        _ observer: (@MainActor (PendingApproval, ApprovalDecision) async -> Void)?
    ) {
        onResolved = observer
    }

    /// Raises one high-risk approval.
    ///
    /// - `.never`: immediately `.denied(reason: "auto-denied")`, never enters pending.
    /// - `.interactive` + session-cache hit (same action already `approvedForSession`):
    ///   immediately `.approved`, codex `with_cached_approval` semantics.
    /// - `.interactive` + miss: publish the pending row and suspend until `resolve`.
    public func request(
        toolName: String,
        arguments: String,
        reason: String
    ) async -> ApprovalDecision {
        switch policy {
        case .never:
            return .denied(reason: "auto-denied")
        case .auto:
            // codex sandbox-allow surface: no asking, pass.
            return .approved
        case .interactive:
            // codex #41159: the review surface is the `snippet` (80 graphemes). Arguments that
            // cannot be shown in full there are refused fail-closed. Never "review a truncated
            // version, execute the full payload" (unreviewed tail bytes must not reach the
            // terminal). This runs before the session cache: a cached approval cannot cover a
            // payload that was never fully reviewed.
            guard ApprovalCore.isReviewable(arguments) else {
                return .denied(reason: ApprovalCore.denialReason(toolName: toolName))
            }
            if sessionApprovedKeys.contains(
                ApprovalCore.approvalCacheKey(toolName: toolName, arguments: arguments))
            {
                return .approved
            }
            let row = PendingApproval(
                toolName: toolName, arguments: arguments,
                snippet: ApprovalCore.snippet(arguments), reason: reason
            )
            // 1) Publish to observers (fire-and-forget, scheduled on the UI's @MainActor).
            if let observer = onPending {
                Task { await observer(row) }
            }
            // 2) Register and suspend until resolve. But the requesting task may end first:
            // ChatView's `stopStreaming()` calls `activeTask?.cancel()` after `cancelInference()`,
            // cancelling exactly the task running `chat(...)`, and the continuation is blind to
            // cancellation. `cancelAll()` clears only the rows registered *at that moment*; a row
            // registered after it is structurally unreachable for a bulk clear. The banner stays,
            // the task hangs forever, and one later click can revive a destructive call whose owner
            // is dead. codex #58350 (Resolve approval prompts when their requests end) fixes exactly
            // this ownership link. (An HTTP disconnect is not the motive: probe 31 measured that it
            // does not cancel the upstream task.)
            return await withTaskCancellationHandler {
                await withCheckedContinuation {
                    (cont: CheckedContinuation<ApprovalDecision, Never>) in
                    // Register first, then check the cancel bit: `onPending` already published this
                    // row, and an early return without registration would leave the banner waiting
                    // for `onResolved` forever. No actor yield between register and clear is what
                    // closes the window where `onCancel` still queues while a click lands first as
                    // `.approved`.
                    pendingByID[row.id] = (row, cont)
                    if Task.isCancelled {
                        abandonPending(id: row.id)
                    }
                }
            } onCancel: {
                // Non-isolated closure → queue back into the actor. When it collides with a user
                // verdict, `resolve`'s removeValue decides the single resume.
                Task { [weak self] in
                    await self?.abandonPending(id: row.id)
                }
            }
        }
    }

    /// The refusal reason for the cancel path. Distinguished from `cancelAll`'s `session-ended`:
    /// that ends the session, this ends one request.
    static let cancelledReason = "request-cancelled"

    /// The request ended while the prompt hangs → translate it into one denial through the one
    /// clearing path `resolve` (removeValue guarantees exactly-once, and `onResolved` clears the
    /// banner on the way). Not found = already consumed.
    private func abandonPending(id: UUID) {
        _ = resolve(id: id, decision: .denied(reason: Self.cancelledReason))
    }

    /// Pending rows → UI. Returns all pending rows in publish order.
    public func snapshot() -> [PendingApproval] {
        pendingByID.values.map(\.row).sorted { $0.createdAt < $1.createdAt }
    }

    /// The UI verdict. A missing `id` (already decided or expired) → `false`.
    @discardableResult
    public func resolve(id: UUID, decision: ApprovalDecision) -> Bool {
        guard let entry = pendingByID.removeValue(forKey: id) else {
            return false
        }
        if decision == .approvedForSession {
            sessionApprovedKeys.insert(
                ApprovalCore.approvalCacheKey(
                    toolName: entry.row.toolName, arguments: entry.row.arguments))
        }
        Task { [onResolved] in
            await onResolved?(entry.row, decision)
        }
        entry.1.resume(returning: decision)
        return true
    }

    /// Clears everything (app close / session reset). Every suspended call receives
    /// `.denied(reason: "session-ended")`, and the session-level approvals are emptied (codex
    /// semantics: an approval is **session-scoped** and dies with the session). Without the clear,
    /// after `resetConversation()` the same tool+arguments would stay approval-free forever,
    /// leaking across sessions.
    public func cancelAll() async {
        let rows = Array(pendingByID.keys)
        for id in rows {
            _ = self.resolve(id: id, decision: .denied(reason: "session-ended"))
        }
        sessionApprovedKeys.removeAll()
    }
}

// MARK: - Pure layer (no actor, tests call directly)

enum ApprovalCore {
    /// The review surface's presentation budget, in graphemes. The single source for `snippet`.
    /// codex #41159 binds reviewability to the review surface itself; ocoreai's review surface is
    /// the approval card's snippet presentation (ChatView), so the budget is pinned here and
    /// neither the gate nor the presentation may hard-code it separately.
    static let reviewSurfaceGraphemes = 80

    /// codex `truncate_text` (`tui/src/text_formatting.rs:89`) verbatim semantics:
    /// ≤ max graphemes → the text itself; > max → the first max-3 graphemes + "..." (total ≤ max).
    /// max < 3 → the first max graphemes, no ellipsis (codex's same branch).
    static func snippet(_ text: String, maxGraphemes: Int = reviewSurfaceGraphemes) -> String {
        let graphemes = Array(text)
        guard graphemes.count > maxGraphemes else {
            return text
        }
        if maxGraphemes >= 3 {
            return String(graphemes.prefix(maxGraphemes - 3)) + "..."
        }
        return String(graphemes.prefix(maxGraphemes))
    }

    /// Aligned with codex #41159 "Reject oversized reviewed terminal input" (semantics, not
    /// line by line): an action the review surface cannot show in full is refused fail-closed.
    /// Never "review a truncated version, execute the full payload" (unreviewed tail bytes must
    /// not reach the terminal).
    static func isReviewable(_ text: String) -> Bool { snippet(text) == text }

    /// The session-level approval cache key. codex `ApprovedForSession` caches by **action
    /// identity** (`UnifiedExecApprovalKey{executable, canonicalized command, cwd}`,
    /// `approvals.rs::cache_keys`; the tool name is for metrics only in codex): approving
    /// "this command" ≠ approving "every command of this tool". On the ocoreai side the action
    /// identity is toolName + arguments (the payload the review surface showed in full), so a
    /// cache hit needs both tool and payload byte-identical; a different payload must ask again
    /// (toward fail-safe).
    static func approvalCacheKey(toolName: String, arguments: String) -> String {
        toolName + "\u{0}" + arguments
    }

    /// The #41159 refusal text (single source of truth, test assertion anchor).
    static func denialReason(toolName: String) -> String {
        "\(toolName) arguments cannot be shown in full on the approval review surface"
            + " (\(reviewSurfaceGraphemes) grapheme max); split into smaller inputs"
    }
}
