import Foundation

// Jellyfin's API shapes, with the field names and casing of its published OpenAPI description.
// Properties are written in camel case and encoded with the first letter raised (`id` → `Id`,
// `imageTags` → `ImageTags`), which is Jellyfin's casing. Empty optionals are left out, as
// Jellyfin leaves out nulls. Only the fields clients use are here.

public struct BaseItemDto: Codable, Sendable, Equatable {
    public var name: String?
    public var originalTitle: String?
    public var serverId: String?
    public var id: String
    public var etag: String?
    public var extraType: String?
    public var dateCreated: String?
    public var canDelete: Bool?
    public var canDownload: Bool?
    public var container: String?
    public var sortName: String?
    public var premiereDate: String?
    public var externalUrls: [ExternalUrl]?
    public var mediaSources: [MediaSourceInfo]?
    public var path: String?
    public var officialRating: String?
    public var overview: String?
    public var taglines: [String]?
    public var genres: [String]?
    public var communityRating: Double?
    public var runTimeTicks: Int64?
    public var playAccess: String?
    public var productionYear: Int?
    public var indexNumber: Int?
    public var parentIndexNumber: Int?
    public var remoteTrailers: [ExternalUrl]?
    public var providerIds: [String: String]?
    public var isHD: Bool?
    public var isFolder: Bool?
    public var parentId: String?
    public var type: String
    public var people: [BaseItemPerson]?
    public var studios: [NameGuidPair]?
    public var genreItems: [NameGuidPair]?
    public var parentLogoItemId: String?
    public var parentBackdropItemId: String?
    public var parentBackdropImageTags: [String]?
    public var localTrailerCount: Int?
    public var userData: UserItemDataDto?
    public var recursiveItemCount: Int?
    public var childCount: Int?
    public var seriesName: String?
    public var seriesId: String?
    public var seasonId: String?
    public var specialFeatureCount: Int?
    public var displayPreferencesId: String?
    public var status: String?
    public var airDays: [String]?
    public var tags: [String]?
    public var primaryImageAspectRatio: Double?
    public var collectionType: String?
    public var seriesPrimaryImageTag: String?
    public var seasonName: String?
    public var mediaStreams: [MediaStream]?
    public var videoType: String?
    public var partCount: Int?
    public var mediaSourceCount: Int?
    public var imageTags: [String: String]?
    public var backdropImageTags: [String]?
    public var screenshotImageTags: [String]?
    public var parentLogoImageTag: String?
    public var seriesThumbImageTag: String?
    public var parentThumbItemId: String?
    public var parentThumbImageTag: String?
    public var parentPrimaryImageItemId: String?
    public var parentPrimaryImageTag: String?
    public var chapters: [ChapterInfo]?
    public var locationType: String?
    public var mediaType: String
    public var endDate: String?
    public var lockedFields: [String]?
    public var lockData: Bool?
    public var hasSubtitles: Bool?
    public var width: Int?
    public var height: Int?

    public init(id: String, type: String, mediaType: String) {
        self.id = id
        self.type = type
        self.mediaType = mediaType
    }
}

public struct ExternalUrl: Codable, Sendable, Equatable {
    public var name: String?
    public var url: String?
}

public struct NameGuidPair: Codable, Sendable, Equatable {
    public var name: String?
    public var id: String
}

public struct BaseItemPerson: Codable, Sendable, Equatable {
    public var name: String?
    public var id: String
    public var role: String?
    public var type: String
}

public struct ChapterInfo: Codable, Sendable, Equatable {
    public var startPositionTicks: Int64
    public var name: String?
}

public struct UserItemDataDto: Codable, Sendable, Equatable {
    public var rating: Double?
    public var playedPercentage: Double?
    public var unplayedItemCount: Int?
    public var playbackPositionTicks: Int64
    public var playCount: Int
    public var isFavorite: Bool
    public var likes: Bool?
    public var lastPlayedDate: String?
    public var played: Bool
    public var key: String
    public var itemId: String
}

public struct BaseItemDtoQueryResult: Codable, Sendable, Equatable {
    public var items: [BaseItemDto]
    public var totalRecordCount: Int
    public var startIndex: Int
}

public struct MediaSourceInfo: Codable, Sendable, Equatable {
    public var `protocol`: String = "File"
    public var id: String?
    public var path: String?
    public var type: String = "Default"
    public var container: String?
    public var size: Int64?
    public var name: String?
    public var isRemote: Bool = false
    public var eTag: String?
    public var runTimeTicks: Int64?
    public var readAtNativeFramerate = false
    public var ignoreDts = false
    public var ignoreIndex = false
    public var genPtsInput = false
    public var supportsTranscoding = false
    public var supportsDirectStream = true
    public var supportsDirectPlay = true
    public var isInfiniteStream = false
    public var useMostCompatibleTranscodingProfile = false
    public var requiresOpening = false
    public var requiresClosing = false
    public var requiresLooping = false
    public var supportsProbing = true
    public var videoType: String? = "VideoFile"
    public var mediaStreams: [MediaStream] = []
    public var mediaAttachments: [String] = []
    public var formats: [String] = []
    public var bitrate: Int?
    public var requiredHttpHeaders: [String: String] = [:]
    public var transcodingSubProtocol: String = "http"
    public var defaultAudioStreamIndex: Int?
    public var defaultSubtitleStreamIndex: Int?
    public var hasSegments = false

    public init() {}
}

public struct MediaStream: Codable, Sendable, Equatable {
    public var codec: String?
    public var language: String?
    public var title: String?
    public var displayTitle: String?
    public var videoRange: String = "Unknown"
    public var videoRangeType: String = "Unknown"
    public var audioSpatialFormat: String = "None"
    public var isInterlaced = false
    public var isAVC: Bool?
    public var channelLayout: String?
    public var bitRate: Int?
    public var bitDepth: Int?
    public var channels: Int?
    public var sampleRate: Int?
    public var isDefault = false
    public var isForced = false
    public var isHearingImpaired = false
    public var isOriginal = false
    public var height: Int?
    public var width: Int?
    public var averageFrameRate: Double?
    public var realFrameRate: Double?
    public var profile: String?
    public var type: String
    public var aspectRatio: String?
    public var index: Int
    public var isExternal = false
    public var deliveryMethod: String?
    public var deliveryUrl: String?
    public var isExternalUrl: Bool?
    public var isTextSubtitleStream = false
    public var supportsExternalStream = false
    public var path: String?
    public var localizedDefault: String?
    public var localizedExternal: String?

    public init(type: String, index: Int) {
        self.type = type
        self.index = index
    }
}

public struct PlaybackInfoResponse: Codable, Sendable, Equatable {
    public var mediaSources: [MediaSourceInfo]
    public var playSessionId: String?
    public var errorCode: String?
}

public struct PublicSystemInfo: Codable, Sendable, Equatable {
    public var localAddress: String?
    public var serverName: String?
    public var version: String?
    public var productName: String?
    public var operatingSystem: String?
    public var id: String?
    public var startupWizardCompleted: Bool?
}

public struct SystemInfo: Codable, Sendable, Equatable {
    public var localAddress: String?
    public var serverName: String?
    public var version: String?
    public var productName: String?
    public var operatingSystem: String?
    public var id: String?
    public var startupWizardCompleted: Bool?
    public var operatingSystemDisplayName: String?
    public var packageName: String?
    public var hasPendingRestart = false
    public var isShuttingDown = false
    public var supportsLibraryMonitor = false
    public var webSocketPortNumber: Int
    public var completedInstallations: [String] = []
    public var canSelfRestart = false
    public var canLaunchWebBrowser = false
    public var programDataPath: String?
    public var webPath: String?
    public var itemsByNamePath: String?
    public var cachePath: String?
    public var logPath: String?
    public var internalMetadataPath: String?
    public var transcodingTempPath: String?
    public var castReceiverApplications: [String] = []
    public var hasUpdateAvailable = false
    public var encoderLocation: String?
    public var systemArchitecture: String?
    /// Lander's own: whether it has anything to play, and why not (apps that do not know it ignore it).
    public var landerStatus: LanderStatus?
}

/// Whether a Lander is set up to play anything, for apps and the admin page.
public struct LanderStatus: Codable, Sendable, Equatable {
    public var hasAddons: Bool
    public var hasStreamAddons: Bool
    public var hasLibraries: Bool
    public var hasMetadata: Bool
    /// A stream addon is there: titles can be played (found by id even with no library).
    public var readyToPlay: Bool
    /// What is missing, in a sentence; nil when nothing is.
    public var message: String?
}

public struct UserConfiguration: Codable, Sendable, Equatable {
    public var audioLanguagePreference: String?
    public var playDefaultAudioTrack = true
    public var subtitleLanguagePreference: String?
    public var displayMissingEpisodes = false
    public var groupedFolders: [String] = []
    public var subtitleMode = "Default"
    public var displayCollectionsView = false
    public var enableLocalPassword = false
    public var orderedViews: [String] = []
    public var latestItemsExcludes: [String] = []
    public var myMediaExcludes: [String] = []
    public var hidePlayedInLatest = true
    public var rememberAudioSelections = true
    public var rememberSubtitleSelections = true
    public var enableNextEpisodeAutoPlay = true

    public init() {}
}

public struct UserPolicy: Codable, Sendable, Equatable {
    public var isAdministrator: Bool
    public var isHidden = true
    public var enableCollectionManagement = false
    public var enableSubtitleManagement = false
    public var enableLyricManagement = false
    public var isDisabled = false
    public var blockedTags: [String] = []
    public var allowedTags: [String] = []
    public var enableUserPreferenceAccess = true
    public var accessSchedules: [String] = []
    public var blockUnratedItems: [String] = []
    public var enableRemoteControlOfOtherUsers = false
    public var enableSharedDeviceControl = false
    public var enableRemoteAccess = true
    public var enableLiveTvManagement = false
    public var enableLiveTvAccess = false
    public var enableMediaPlayback = true
    public var enableAudioPlaybackTranscoding = false
    public var enableVideoPlaybackTranscoding = false
    public var enablePlaybackRemuxing = false
    public var forceRemoteSourceTranscoding = false
    public var enableContentDeletion = false
    public var enableContentDeletionFromFolders: [String] = []
    public var enableContentDownloading = false
    public var enableSyncTranscoding = false
    public var enableMediaConversion = false
    public var enabledDevices: [String] = []
    public var enableAllDevices = true
    public var enabledChannels: [String] = []
    public var enableAllChannels = true
    public var enabledFolders: [String] = []
    public var enableAllFolders = true
    public var invalidLoginAttemptCount = 0
    public var loginAttemptsBeforeLockout = -1
    public var maxActiveSessions = 0
    public var enablePublicSharing = false
    public var blockedMediaFolders: [String] = []
    public var blockedChannels: [String] = []
    public var remoteClientBitrateLimit = 0
    public var authenticationProviderId = "Lander.Authentication"
    public var passwordResetProviderId = "Lander.PasswordReset"
    public var syncPlayAccess = "None"

    public init(isAdministrator: Bool) {
        self.isAdministrator = isAdministrator
    }
}

public struct UserDto: Codable, Sendable, Equatable {
    public var name: String?
    public var serverId: String?
    public var serverName: String?
    public var id: String
    public var hasPassword = true
    public var hasConfiguredPassword = true
    public var hasConfiguredEasyPassword = false
    public var enableAutoLogin = false
    public var lastLoginDate: String?
    public var lastActivityDate: String?
    public var configuration = UserConfiguration()
    public var policy: UserPolicy
}

public struct ClientCapabilitiesDto: Codable, Sendable, Equatable {
    public var playableMediaTypes: [String] = ["Video"]
    public var supportedCommands: [String] = []
    public var supportsMediaControl = false
    public var supportsPersistentIdentifier = true
}

public struct SessionInfoDto: Codable, Sendable, Equatable {
    public var additionalUsers: [String] = []
    public var capabilities = ClientCapabilitiesDto()
    public var remoteEndPoint: String?
    public var playableMediaTypes: [String] = ["Video"]
    public var id: String?
    public var userId: String
    public var userName: String?
    public var client: String?
    public var lastActivityDate: String
    public var lastPlaybackCheckIn: String
    public var deviceName: String?
    public var deviceId: String?
    public var applicationVersion: String?
    public var isActive = true
    public var supportsMediaControl = false
    public var supportsRemoteControl = false
    public var nowPlayingQueue: [String] = []
    public var hasCustomDeviceName = false
    public var serverId: String?
    public var supportedCommands: [String] = []
}

public struct AuthenticationResult: Codable, Sendable, Equatable {
    public var user: UserDto?
    public var sessionInfo: SessionInfoDto?
    public var accessToken: String?
    public var serverId: String?
}

/// The encoder and decoder that write and read Jellyfin's casing.
public enum JellyfinJSON {
    struct Key: CodingKey {
        var stringValue: String
        var intValue: Int?
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.intValue = intValue; stringValue = String(intValue) }
    }

    /// `eTag` → `ETag`, `isHD` → `IsHD`, everything else: the first letter raised.
    static func pascal(_ key: String) -> String {
        guard let first = key.first else { return key }
        return first.uppercased() + key.dropFirst()
    }

    static func camel(_ key: String) -> String {
        if key == "ETag" { return "eTag" }
        if key == "IsHD" { return "isHD" }
        if key == "IsAVC" { return "isAVC" }
        guard let first = key.first else { return key }
        return first.lowercased() + key.dropFirst()
    }

    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .custom { path in Key(pascal(path.last!.stringValue)) }
        e.outputFormatting = [.withoutEscapingSlashes]
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .custom { path in Key(camel(path.last!.stringValue)) }
        return d
    }

    public static func encode<T: Encodable>(_ value: T) -> Data {
        (try? encoder.encode(value)) ?? Data("{}".utf8)
    }
}
