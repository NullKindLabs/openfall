import Foundation

public struct LocalHardwareProfile: Codable, Equatable, Sendable {
  public let totalMemoryBytes: Int64
  public let availableMemoryBytes: Int64?
  public let cpuCoreCount: Int
  public let isAppleSilicon: Bool
  public let unifiedMemory: Bool

  public init(
    totalMemoryBytes: Int64,
    availableMemoryBytes: Int64? = nil,
    cpuCoreCount: Int,
    isAppleSilicon: Bool,
    unifiedMemory: Bool? = nil
  ) {
    self.totalMemoryBytes = max(0, totalMemoryBytes)
    self.availableMemoryBytes = availableMemoryBytes.map { max(0, $0) }
    self.cpuCoreCount = max(1, cpuCoreCount)
    self.isAppleSilicon = isAppleSilicon
    self.unifiedMemory = unifiedMemory ?? isAppleSilicon
  }

  /// Conservative share of memory available to model weights + KV cache after reserving OS overhead.
  public var usableModelMemoryBytes: Int64 {
    let reserve: Int64 = 2 * 1024 * 1024 * 1024
    let fraction = isAppleSilicon ? 0.70 : 0.55
    let capped = Int64(Double(totalMemoryBytes) * fraction)
    return max(0, min(capped, totalMemoryBytes - reserve))
  }

  public var totalMemoryLabel: String {
    let gib = Double(totalMemoryBytes) / 1_073_741_824
    return String(format: "%.0f GB", gib)
  }
}

public enum LocalHardwareDetector {
  /// Pure ProcessInfo/architecture snapshot. Never shells out to system_profiler or other commands.
  public static func current() -> LocalHardwareProfile {
    let memory = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
    let cores = max(1, ProcessInfo.processInfo.activeProcessorCount)
    #if arch(arm64) && os(macOS)
      let appleSilicon = true
    #else
      let appleSilicon = false
    #endif
    return LocalHardwareProfile(
      totalMemoryBytes: memory,
      availableMemoryBytes: nil,
      cpuCoreCount: cores,
      isAppleSilicon: appleSilicon,
      unifiedMemory: appleSilicon
    )
  }
}

public enum LocalModelFit: String, Codable, Equatable, Sendable {
  case comfortable
  case fits
  case tight
  case insufficient
  case unknown

  public var label: String {
    switch self {
    case .comfortable: "Fits comfortably"
    case .fits: "Fits"
    case .tight: "Fits with a smaller context"
    case .insufficient: "Too large for this Mac"
    case .unknown: "Unknown"
    }
  }
}

public struct LocalQuantizationSuggestion: Equatable, Sendable {
  public let name: String
  public let bitsPerWeight: Double
  public let estimatedWeightsBytes: Int64?
  public let estimatedTotalMemoryBytes: Int64?
  public let fits: Bool
  public let isCurrent: Bool

  public init(
    name: String,
    bitsPerWeight: Double,
    estimatedWeightsBytes: Int64?,
    estimatedTotalMemoryBytes: Int64?,
    fits: Bool,
    isCurrent: Bool
  ) {
    self.name = name
    self.bitsPerWeight = bitsPerWeight
    self.estimatedWeightsBytes = estimatedWeightsBytes
    self.estimatedTotalMemoryBytes = estimatedTotalMemoryBytes
    self.fits = fits
    self.isCurrent = isCurrent
  }
}

public struct LocalModelHardwareRecommendation: Equatable, Sendable {
  public let fit: LocalModelFit
  public let estimatedWeightsBytes: Int64
  public let estimatedKVCacheBytesPerToken: Int64?
  public let estimatedTotalMemoryBytes: Int64?
  public let recommendedContextTokens: Int?
  public let maxContextTokens: Int?
  public let usableMemoryBytes: Int64
  public let suggestions: [LocalQuantizationSuggestion]
  public let notes: [String]

  public var summary: String {
    var parts: [String] = [fit.label]
    if let recommendedContextTokens {
      parts.append("\(recommendedContextTokens) ctx")
    }
    return parts.joined(separator: " · ")
  }
}

public enum LocalHardwareAdvisor {
  public static func recommendation(
    for record: LocalModelRecord,
    hardware: LocalHardwareProfile = LocalHardwareDetector.current()
  ) -> LocalModelHardwareRecommendation {
    recommendation(
      fileSizeBytes: record.fileSizeBytes,
      metadata: record.metadata,
      hardware: hardware
    )
  }

  public static func recommendation(
    fileSizeBytes: Int64,
    metadata: GGUFMetadata,
    hardware: LocalHardwareProfile
  ) -> LocalModelHardwareRecommendation {
    let weights = max(0, fileSizeBytes)
    let usable = hardware.usableModelMemoryBytes
    let overhead = 512 * 1024 * 1024 + weights / 10
    var notes: [String] = []

    let kvBytesPerToken = estimateKVCacheBytesPerToken(metadata: metadata)
    if kvBytesPerToken == nil {
      notes.append("KV cache size could not be estimated from GGUF metadata.")
    }
    let assumedContext: Int
    if let context = metadata.contextLength, context > 0 {
      assumedContext = context
    } else {
      assumedContext = 4096
      notes.append("Context length was not in metadata; 4096 tokens assumed for estimates.")
    }
    if metadata.truncated {
      notes.append("GGUF metadata was truncated; estimates use the available fields.")
    }

    let kvAtConfigured = kvBytesPerToken.map { $0 * Int64(assumedContext) } ?? 0
    let totalAtConfigured = weights + overhead + kvAtConfigured
    let fit: LocalModelFit
    if usable <= 0 {
      fit = .unknown
    } else if weights + overhead > usable {
      fit = .insufficient
    } else if Double(totalAtConfigured) <= Double(usable) * 0.80 {
      fit = .comfortable
    } else if totalAtConfigured <= usable {
      fit = .fits
    } else {
      fit = .tight
    }

    var recommendedContext: Int?
    if let kvBytesPerToken, kvBytesPerToken > 0 {
      let available = usable - weights - overhead
      if available > 0 {
        let tokens = Int(Double(available) / Double(kvBytesPerToken))
        let rounded = (tokens / 256) * 256
        recommendedContext = max(0, min(assumedContext, rounded))
      } else {
        recommendedContext = 0
      }
    } else {
      recommendedContext = assumedContext
    }

    if fit == .tight, let recommendedContext {
      notes.append("Use about \(recommendedContext) tokens of context or a smaller quantization to fit comfortably.")
    }
    if fit == .insufficient {
      notes.append("Choose a smaller quantization; this model's weights exceed usable memory.")
    }
    if hardware.isAppleSilicon {
      notes.append("Apple silicon unified memory estimate reserves \(hardware.usableModelMemoryBytes / (1024 * 1024)) MiB for model and KV cache.")
    }

    var suggestions: [LocalQuantizationSuggestion] = []
    if let parameters = metadata.parameterCount, parameters > 0 {
      let kvBytes = kvBytesPerToken.map { $0 * Int64(min(assumedContext, 4096)) } ?? 0
      for option in LocalQuantization.suggestions {
        let estimatedWeights = Int64(Double(parameters) * option.bitsPerWeight / 8.0 * 1.05)
        let total = estimatedWeights + overhead + kvBytes
        suggestions.append(
          LocalQuantizationSuggestion(
            name: option.name,
            bitsPerWeight: option.bitsPerWeight,
            estimatedWeightsBytes: estimatedWeights,
            estimatedTotalMemoryBytes: total,
            fits: usable > 0 && total <= usable,
            isCurrent: metadata.quantization == option.name
          ))
      }
    } else {
      notes.append("Parameter count unavailable; other quantization estimates are omitted.")
    }

    return LocalModelHardwareRecommendation(
      fit: fit,
      estimatedWeightsBytes: weights,
      estimatedKVCacheBytesPerToken: kvBytesPerToken,
      estimatedTotalMemoryBytes: totalAtConfigured,
      recommendedContextTokens: recommendedContext,
      maxContextTokens: metadata.contextLength,
      usableMemoryBytes: usable,
      suggestions: suggestions,
      notes: notes
    )
  }

  /// KV cache bytes per token assuming f16 K and V caches (2 bytes each).
  public static func estimateKVCacheBytesPerToken(metadata: GGUFMetadata) -> Int64? {
    guard let layers = metadata.blockCount, layers > 0,
      let embedding = metadata.embeddingLength, embedding > 0,
      let heads = metadata.headCount, heads > 0
    else { return nil }
    let headDimension = max(1, embedding / heads)
    let kvHeads = max(1, metadata.headCountKV ?? heads)
    let bytes = Double(layers) * Double(kvHeads) * Double(headDimension) * 2.0 * 2.0
    guard bytes.isFinite, bytes > 0, bytes < Double(Int64.max) else { return nil }
    return Int64(bytes.rounded(.up))
  }
}
