import OpenfallCore
import SwiftUI

/// Connect, consent explanation, account switcher, reconnect, and disconnect UI for Sign in with ChatGPT.
struct ChatGPTConnectionView: View {
  @Bindable var providers: ProviderController
  @State private var acknowledgedConsent = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let profile = providers.activeChatGPTProfile {
        connectedCard(profile)
      } else {
        consentCard
      }

      if let status = providers.chatGPTStatus, !status.isEmpty {
        Text(status)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let error = providers.chatGPTError, !error.isEmpty {
        Text(error)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var consentCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Optional ChatGPT plan usage (preview)")
        .font(Look.ours(12.5, .semibold))
        .foregroundStyle(Look.ink)
      Text(
        "Signing in opens your browser to authorize Windwake directly with OpenAI. Eligible Plus/Pro plan limits and shared app caps apply. For tasks you run with ChatGPT, your request, visible Accessibility text from allowed apps, and matching browser page names/addresses are sent to OpenAI’s Responses API (store: false). Windwake never imports Codex credentials, reads ChatGPT web sessions or chat history, or collects passwords. Tokens stay in your Mac’s Keychain."
      )
      .font(Look.ours(11.5))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)

      Toggle(
        "I understand what is sent and that plan limits apply.",
        isOn: $acknowledgedConsent
      )
      .font(Look.ours(11.5))
      .accessibilityLabel("Acknowledge ChatGPT data sharing and plan limits")

      if let pending = providers.pendingChatGPTRegistration {
        HStack(spacing: 8) {
          Text("Pending registration \(pending.clientID.suffix(6)) saved for retry.")
            .font(Look.ours(10.5))
            .foregroundStyle(Look.quiet)
          Button("Start over") { providers.discardPendingChatGPTRegistration() }
            .buttonStyle(.link)
            .font(Look.ours(10.5))
        }
      }

      HStack(spacing: 8) {
        if providers.isChatGPTSigningIn {
          Button("Cancel sign-in") { providers.cancelChatGPTSignIn() }
            .buttonStyle(WordButton())
          ProgressView().controlSize(.small)
        } else {
          Button("Continue with ChatGPT") { providers.connectChatGPT() }
            .buttonStyle(WordButton(isMain: true))
            .disabled(!acknowledgedConsent)
        }
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
  }

  private func connectedCard(_ profile: SIWCProfile) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 8) {
        Image(
          systemName: profile.canUsePlan
            ? "person.crop.circle.badge.checkmark"
            : "person.crop.circle.badge.exclamationmark"
        )
        .foregroundStyle(profile.canUsePlan ? Look.moss : Look.amber)
        .font(Look.ours(15))
        VStack(alignment: .leading, spacing: 2) {
          Text(profile.pickerLabel(among: providers.chatGPTProfiles))
            .font(Look.ours(12.5, .semibold))
            .foregroundStyle(Look.ink)
          Text(
            [
              profile.accountRef.planLabel,
              profile.isSignedIn ? "Tokens in Keychain" : "Registration saved",
              profile.shortClientLabel,
            ].compactMap { $0 }.joined(separator: " · ")
          )
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
        }
        Spacer(minLength: 8)
        Link("Manage usage", destination: SIWCConfiguration.usageSettingsURL)
          .font(Look.ours(11))
      }

      if providers.chatGPTProfiles.count > 1 {
        Picker(
          "Account",
          selection: Binding(
            get: { profile.id },
            set: { providers.switchChatGPTAccount($0) }
          )
        ) {
          ForEach(providers.chatGPTProfiles) { item in
            Text(item.pickerLabel(among: providers.chatGPTProfiles)).tag(item.id)
          }
        }
        .pickerStyle(.menu)
        .font(Look.ours(11.5))
      }

      HStack(spacing: 8) {
        if providers.isChatGPTSigningIn {
          Button("Cancel sign-in") { providers.cancelChatGPTSignIn() }
            .buttonStyle(WordButton())
          ProgressView().controlSize(.small)
        } else if !profile.isSignedIn {
          Button("Continue with ChatGPT") { providers.reconnectChatGPT(profileID: profile.id) }
            .buttonStyle(WordButton(isMain: true))
          Button("Add account") { providers.connectChatGPT() }
            .buttonStyle(WordButton())
          Button("Remove", role: .destructive) {
            providers.removeChatGPTAccount(profileID: profile.id)
          }
          .buttonStyle(WordButton(isDestructive: true))
        } else {
          if !profile.planUsageEnabled {
            Button("Enable ChatGPT plan usage") {
              providers.enableChatGPTPlanUsage(profileID: profile.id)
            }
            .buttonStyle(WordButton(isMain: true))
          } else {
            Button("Reconnect") { providers.reconnectChatGPT(profileID: profile.id) }
              .buttonStyle(WordButton())
          }
          Button("Add account") { providers.connectChatGPT() }
            .buttonStyle(WordButton())
          Button("Sign out", role: .destructive) {
            providers.disconnectChatGPT(profileID: profile.id)
          }
          .buttonStyle(WordButton(isDestructive: true))
        }
      }

      if profile.isSignedIn && !profile.planUsageEnabled {
        Text(
          "Signed in, but ChatGPT plan usage permission was not granted. Enable plan usage or switch to an OpenCode API key."
        )
        .font(Look.ours(10.5))
        .foregroundStyle(Look.amber)
        .fixedSize(horizontal: false, vertical: true)
      }

      if let pending = providers.pendingChatGPTRegistration {
        HStack(spacing: 8) {
          Text("Pending registration \(pending.clientID.suffix(6)) saved for retry.")
            .font(Look.ours(10.5))
            .foregroundStyle(Look.quiet)
          Button("Start over") { providers.discardPendingChatGPTRegistration() }
            .buttonStyle(.link)
            .font(Look.ours(10.5))
        }
      }

      Text("Plan allowances and shared app caps apply. Remote requests send allowed Accessibility text and matching browser addresses with store: false.")
        .font(Look.ours(10.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.fill, in: RoundedRectangle(cornerRadius: 8))
  }
}
