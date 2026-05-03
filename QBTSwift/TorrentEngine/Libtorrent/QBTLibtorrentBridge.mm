#import "QBTLibtorrentBridge.h"

#import <CommonCrypto/CommonDigest.h>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/address.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/hex.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/peer_class_type_filter.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/socket.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/write_resume_data.hpp>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <iterator>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <random>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace {

NSString *const QBTLibtorrentBridgeErrorDomain = @"QBTSwift.LibtorrentBridge";

enum QBTLibtorrentBridgeErrorCode : NSInteger {
    QBTLibtorrentBridgeErrorInvalidMagnet = 1,
    QBTLibtorrentBridgeErrorAddTorrentFailed = 2,
    QBTLibtorrentBridgeErrorTimeout = 3,
    QBTLibtorrentBridgeErrorFileSystem = 4,
    QBTLibtorrentBridgeErrorSelfTestFailed = 5,
    QBTLibtorrentBridgeErrorMissingTorrent = 6,
    QBTLibtorrentBridgeErrorUnexpected = 99
};

using Clock = std::chrono::steady_clock;

constexpr int QBTDefaultListenPort = 49889;
constexpr int QBTDefaultMaximumConnections = 500;
constexpr int QBTDefaultMaximumConnectionsPerTorrent = 100;

NSString *StringFromStdString(std::string const& value) {
    return [[NSString alloc] initWithBytes:value.data()
                                    length:value.size()
                                  encoding:NSUTF8StringEncoding] ?: @"";
}

std::string StdStringFromNSString(NSString *value) {
    return std::string([value UTF8String] ?: "");
}

NSString *StringFromCString(char const *value) {
    return StringFromStdString(value == nullptr ? "" : value);
}

NSError *BridgeError(QBTLibtorrentBridgeErrorCode code, NSString *message) {
    return [NSError errorWithDomain:QBTLibtorrentBridgeErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

void AssignError(NSError **error, QBTLibtorrentBridgeErrorCode code, NSString *message) {
    if (error != nullptr) {
        *error = BridgeError(code, message);
    }
}

NSString *StateName(lt::torrent_status::state_t state) {
    switch (static_cast<int>(state)) {
    case 0:
        return @"queued_for_checking";
    case 1:
        return @"checking_files";
    case 2:
        return @"downloading_metadata";
    case 3:
        return @"downloading";
    case 4:
        return @"finished";
    case 5:
        return @"seeding";
    case 6:
        return @"allocating";
    case 7:
        return @"checking_resume_data";
    default:
        return @"unknown";
    }
}

NSString *AddressString(lt::address const& address) {
    return StringFromStdString(address.to_string());
}

NSString *EndpointString(lt::address const& address, int port) {
    NSString *addressString = AddressString(address);
    if (address.is_v6()) {
        return [NSString stringWithFormat:@"[%@]:%d", addressString, port];
    }
    return [NSString stringWithFormat:@"%@:%d", addressString, port];
}

NSString *EndpointString(lt::tcp::endpoint const& endpoint) {
    return EndpointString(endpoint.address(), endpoint.port());
}

std::string InfoHashString(lt::info_hash_t const& infoHashes) {
    if (!infoHashes.has_v1() && !infoHashes.has_v2()) {
        return "";
    }

    lt::sha1_hash hash = infoHashes.get_best();
    return lt::aux::to_hex(std::string(hash.data(), lt::sha1_hash::size()));
}

lt::torrent_status CurrentStatus(lt::torrent_handle const& handle) {
    return handle.status(
        lt::torrent_handle::query_name
        | lt::torrent_handle::query_save_path
        | lt::torrent_handle::query_accurate_download_counters
    );
}

void AttachResumeData(NSMutableDictionary<NSString *, id> *payload,
                      lt::torrent_handle const& handle);

NSMutableDictionary<NSString *, id> *StatusPayload(lt::torrent_status const& status) {
    BOOL isPaused = static_cast<bool>(status.flags & lt::torrent_flags::paused);
    BOOL isAutoManaged = static_cast<bool>(status.flags & lt::torrent_flags::auto_managed);
    NSMutableDictionary<NSString *, id> *payload = [@{
        @"name": StringFromStdString(status.name),
        @"progress": @(status.progress),
        @"download_rate": @(status.download_rate),
        @"upload_rate": @(status.upload_rate),
        @"total_done": @(status.total_done),
        @"total_wanted": @(status.total_wanted),
        @"num_peers": @(status.num_peers),
        @"num_seeds": @(status.num_seeds),
        @"state": StateName(status.state),
        @"is_seed": @(status.is_seeding),
        @"has_metadata": @(status.has_metadata),
        @"is_paused": @(isPaused),
        @"is_auto_managed": @(isAutoManaged),
        @"is_forced_start": @(!isAutoManaged && !isPaused),
        @"queue_position": @(static_cast<int>(status.queue_position)),
        @"available_pieces": @(status.num_pieces),
        @"distributed_copies": @(status.distributed_copies)
    } mutableCopy];

    std::string infoHash = InfoHashString(status.info_hashes);
    if (!infoHash.empty()) {
        payload[@"info_hash"] = StringFromStdString(infoHash);
    }

    if (!status.save_path.empty()) {
        payload[@"save_path"] = StringFromStdString(status.save_path);
    }

    return payload;
}

NSArray<NSDictionary<NSString *, id> *> *FilePayloads(lt::torrent_handle const& handle,
                                                       lt::torrent_status const& status) {
    if (!status.has_metadata) {
        return @[];
    }

    std::shared_ptr<const lt::torrent_info> torrentInfo = handle.torrent_file();
    if (!torrentInfo) {
        return @[];
    }

    lt::file_storage const& storage = torrentInfo->files();
    std::vector<std::int64_t> completedBytes;
    try {
        completedBytes = handle.file_progress();
    } catch (...) {
        completedBytes.clear();
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *files = [NSMutableArray array];
    for (int index = 0; index < storage.num_files(); ++index) {
        lt::file_index_t fileIndex(index);
        std::int64_t size = storage.file_size(fileIndex);
        std::int64_t completed = index < static_cast<int>(completedBytes.size()) ? completedBytes[index] : 0;
        double progress = size > 0 ? static_cast<double>(completed) / static_cast<double>(size) : 1.0;

        [files addObject:@{
            @"path": StringFromStdString(storage.file_path(fileIndex)),
            @"size_bytes": @(size),
            @"completed_bytes": @(completed),
            @"progress": @(std::clamp(progress, 0.0, 1.0)),
            @"priority": @"normal"
        }];
    }

    return files;
}

NSMutableDictionary<NSString *, id> *StatusPayload(lt::torrent_handle const& handle) {
    lt::torrent_status status = CurrentStatus(handle);
    NSMutableDictionary<NSString *, id> *payload = StatusPayload(status);
    if (payload[@"info_hash"] == nil) {
        std::string infoHash = InfoHashString(handle.info_hashes());
        if (!infoHash.empty()) {
            payload[@"info_hash"] = StringFromStdString(infoHash);
        }
    }
    if (status.has_metadata) {
        std::shared_ptr<const lt::torrent_info> torrentInfo = handle.torrent_file();
        if (torrentInfo) {
            payload[@"piece_count"] = @(torrentInfo->num_pieces());
            payload[@"files"] = FilePayloads(handle, status);
        }
    }
    payload[@"download_limit"] = @(handle.download_limit());
    payload[@"upload_limit"] = @(handle.upload_limit());
    payload[@"max_connections"] = @(handle.max_connections());
    AttachResumeData(payload, handle);
    return payload;
}

void AppendEvent(NSMutableArray<NSDictionary<NSString *, id> *> *events,
                 NSString *event,
                 NSDictionary<NSString *, id> *payload = @{}) {
    NSMutableDictionary<NSString *, id> *dictionary = [@{@"event": event} mutableCopy];
    [dictionary addEntriesFromDictionary:payload];
    [events addObject:dictionary];
}

struct NetworkBinding {
    std::string listenInterfaces;
    std::string outgoingInterfaces;
    bool allowIncomingConnections;
    bool portMappingEnabled;
};

NetworkBinding ProductionNetworkBinding() {
    return {
        "0.0.0.0:" + std::to_string(QBTDefaultListenPort) + ",[::]:" + std::to_string(QBTDefaultListenPort),
        "",
        true,
        true
    };
}

NetworkBinding ExplicitNetworkBinding(std::string listenInterfaces) {
    return {
        std::move(listenInterfaces),
        "",
        true,
        false
    };
}

lt::session MakeSession(NetworkBinding const& binding) {
    lt::settings_pack settings;
    settings.set_str(lt::settings_pack::user_agent, "QBTSwift/1.0");
    settings.set_bool(lt::settings_pack::enable_dht, true);
    settings.set_bool(lt::settings_pack::enable_lsd, true);
    settings.set_bool(lt::settings_pack::enable_upnp, binding.portMappingEnabled);
    settings.set_bool(lt::settings_pack::enable_natpmp, binding.portMappingEnabled);
    settings.set_bool(lt::settings_pack::use_dht_as_fallback, false);
    settings.set_bool(lt::settings_pack::listen_system_port_fallback, true);
    settings.set_bool(lt::settings_pack::announce_to_all_trackers, true);
    settings.set_bool(lt::settings_pack::announce_to_all_tiers, true);
    settings.set_bool(lt::settings_pack::enable_incoming_tcp, true);
    settings.set_bool(lt::settings_pack::enable_outgoing_tcp, true);
    settings.set_bool(lt::settings_pack::enable_incoming_utp, true);
    settings.set_bool(lt::settings_pack::enable_outgoing_utp, true);
    settings.set_str(lt::settings_pack::listen_interfaces, binding.listenInterfaces);
    if (!binding.outgoingInterfaces.empty()) {
        settings.set_str(lt::settings_pack::outgoing_interfaces, binding.outgoingInterfaces);
    }
    settings.set_str(
        lt::settings_pack::dht_bootstrap_nodes,
        "dht.libtorrent.org:25401,dht.transmissionbt.com:6881,router.bittorrent.com:6881"
    );
    settings.set_int(lt::settings_pack::connections_limit, QBTDefaultMaximumConnections);
    settings.set_int(lt::settings_pack::active_downloads, -1);
    settings.set_int(lt::settings_pack::active_seeds, -1);
    settings.set_int(lt::settings_pack::active_limit, -1);
    settings.set_int(lt::settings_pack::active_tracker_limit, -1);
    settings.set_int(lt::settings_pack::active_dht_limit, -1);
    settings.set_int(lt::settings_pack::active_lsd_limit, -1);
    settings.set_int(
        lt::settings_pack::alert_mask,
        static_cast<int>(
            lt::alert::peer_notification
            | lt::alert::port_mapping_notification
            | lt::alert::tracker_notification
            | lt::alert::connect_notification
            | lt::alert::status_notification
            | lt::alert::error_notification
            | lt::alert::storage_notification
            | lt::alert::dht_notification
        )
    );
    return lt::session(settings);
}

struct SharedDownloadSession {
    NetworkBinding binding;
    lt::session session;
    std::vector<lt::torrent_handle> handles;
    std::mutex mutex;
    bool enablePeerExchange;
    int maximumConnectionsPerTorrent;

    SharedDownloadSession()
        : binding(ProductionNetworkBinding())
        , session(MakeSession(binding))
        , enablePeerExchange(true)
        , maximumConnectionsPerTorrent(QBTDefaultMaximumConnectionsPerTorrent) {}
};

SharedDownloadSession& DownloadSession() {
    static SharedDownloadSession state;
    return state;
}

void MarkTorrentReadyToStart(lt::add_torrent_params& parameters, bool forced) {
    parameters.flags &= ~lt::torrent_flags::paused;
    if (forced) {
        parameters.flags &= ~lt::torrent_flags::auto_managed;
    } else {
        parameters.flags |= lt::torrent_flags::auto_managed;
    }
}

void ApplyPeerExchangePreference(lt::add_torrent_params& parameters, bool enabled) {
    if (enabled) {
        parameters.flags &= ~lt::torrent_flags::disable_pex;
    } else {
        parameters.flags |= lt::torrent_flags::disable_pex;
    }
}

void ApplyPerTorrentSessionSettings(lt::torrent_handle const& handle,
                                    int maximumConnectionsPerTorrent,
                                    bool enablePeerExchange) {
    if (!handle.is_valid()) {
        return;
    }

    handle.set_max_connections(maximumConnectionsPerTorrent);
    if (enablePeerExchange) {
        handle.unset_flags(lt::torrent_flags::disable_pex);
    } else {
        handle.set_flags(lt::torrent_flags::disable_pex);
    }
}

void StartTorrent(lt::torrent_handle const& handle, bool forced) {
    if (forced) {
        handle.unset_flags(lt::torrent_flags::auto_managed);
    } else {
        handle.set_flags(lt::torrent_flags::auto_managed);
    }
    handle.resume();
    handle.force_reannounce(0);
    handle.force_dht_announce();
}

void PauseTorrent(lt::torrent_handle const& handle) {
    handle.unset_flags(lt::torrent_flags::auto_managed);
    handle.pause();
}

int TorrentLimitFromNSInteger(NSInteger limit) {
    if (limit <= 0) {
        return 0;
    }

    NSInteger maximum = static_cast<NSInteger>((std::numeric_limits<int>::max)());
    return static_cast<int>(std::min(limit, maximum));
}

int UnlimitedLimitFromNSInteger(NSInteger limit) {
    if (limit <= 0) {
        return -1;
    }

    NSInteger maximum = static_cast<NSInteger>((std::numeric_limits<int>::max)());
    return static_cast<int>(std::min(limit, maximum));
}

int PositiveSettingFromNSInteger(NSInteger value, int defaultValue) {
    if (value <= 0) {
        return defaultValue;
    }

    NSInteger maximum = static_cast<NSInteger>((std::numeric_limits<int>::max)());
    return static_cast<int>(std::min(value, maximum));
}

void ApplyPeerClassRateFilters(lt::session& session,
                               bool limitUTPRate,
                               bool limitLocalPeerRates) {
    lt::peer_class_type_filter filter = session.get_peer_class_type_filter();

    auto applyToAllSocketTypes = [&](lt::peer_class_t peerClass, bool allowed) {
        using socket_type = lt::peer_class_type_filter::socket_type_t;
        socket_type const socketTypes[] = {
            socket_type::tcp_socket,
            socket_type::utp_socket,
            socket_type::ssl_tcp_socket,
            socket_type::ssl_utp_socket,
            socket_type::i2p_socket
        };

        for (socket_type const socketType : socketTypes) {
            if (allowed) {
                filter.allow(socketType, peerClass);
            } else {
                filter.disallow(socketType, peerClass);
            }
        }
    };

    if (limitUTPRate) {
        filter.allow(
            lt::peer_class_type_filter::utp_socket,
            lt::session_handle::global_peer_class_id
        );
        filter.allow(
            lt::peer_class_type_filter::ssl_utp_socket,
            lt::session_handle::global_peer_class_id
        );
    } else {
        filter.disallow(
            lt::peer_class_type_filter::utp_socket,
            lt::session_handle::global_peer_class_id
        );
        filter.disallow(
            lt::peer_class_type_filter::ssl_utp_socket,
            lt::session_handle::global_peer_class_id
        );
    }

    applyToAllSocketTypes(
        lt::session_handle::local_peer_class_id,
        !limitLocalPeerRates
    );

    session.set_peer_class_type_filter(filter);
}

int ListenPortFromNSInteger(NSInteger port) {
    if (port < 0 || port > 65535) {
        return QBTDefaultListenPort;
    }

    return static_cast<int>(port);
}

std::string ListenInterfacesForPort(NSInteger port) {
    int listenPort = ListenPortFromNSInteger(port);
    return "0.0.0.0:" + std::to_string(listenPort) + ",[::]:" + std::to_string(listenPort);
}

NSString *TrimmedString(NSString *value) {
    if (value == nil) {
        return @"";
    }

    return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
}

std::optional<int> ProxyTypeFromKind(NSString *kind) {
    NSString *normalizedKind = TrimmedString(kind).lowercaseString;
    if ([normalizedKind isEqualToString:@"none"]) {
        return lt::settings_pack::none;
    }
    if ([normalizedKind isEqualToString:@"http"]) {
        return lt::settings_pack::http;
    }
    if ([normalizedKind isEqualToString:@"socks5"]) {
        return lt::settings_pack::socks5;
    }

    return std::nullopt;
}

NSString *NormalizedInfoHash(NSString *infoHash) {
    NSString *normalized = infoHash.lowercaseString;
    NSString *prefix = @"btih:";
    if ([normalized hasPrefix:prefix]) {
        return [normalized substringFromIndex:prefix.length];
    }
    return normalized;
}

std::optional<lt::add_torrent_params> AddTorrentParametersFromResumeData(NSData *resumeData) {
    if (resumeData == nil || resumeData.length == 0) {
        return std::nullopt;
    }

    lt::error_code resumeError;
    char const *bytes = static_cast<char const *>(resumeData.bytes);
    lt::add_torrent_params parameters = lt::read_resume_data(
        lt::span<char const>(bytes, resumeData.length),
        resumeError
    );
    if (resumeError) {
        return std::nullopt;
    }

    return parameters;
}

void ApplyStartState(lt::add_torrent_params& parameters, BOOL startImmediately) {
    if (startImmediately) {
        MarkTorrentReadyToStart(parameters, false);
    } else {
        parameters.flags |= lt::torrent_flags::paused;
        parameters.flags &= ~lt::torrent_flags::auto_managed;
    }
}

NSString *EncodedResumeData(lt::torrent_handle const& handle) {
    if (!handle.is_valid()) {
        return nil;
    }

    try {
        lt::add_torrent_params parameters = handle.get_resume_data(lt::torrent_handle::save_info_dict);
        std::vector<char> bytes = lt::write_resume_data_buf(parameters);
        if (bytes.empty()) {
            return nil;
        }

        NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
        return [data base64EncodedStringWithOptions:0];
    } catch (...) {
        return nil;
    }
}

void AttachResumeData(NSMutableDictionary<NSString *, id> *payload,
                      lt::torrent_handle const& handle) {
    NSString *resumeData = EncodedResumeData(handle);
    if (resumeData.length > 0) {
        payload[@"resume_data"] = resumeData;
    }
}

std::vector<lt::torrent_handle>::iterator FindHandle(SharedDownloadSession& shared, NSString *infoHash) {
    std::string wanted = StdStringFromNSString(NormalizedInfoHash(infoHash));
    return std::find_if(shared.handles.begin(), shared.handles.end(), [&](lt::torrent_handle const& candidate) {
        return candidate.is_valid() && InfoHashString(candidate.info_hashes()) == wanted;
    });
}

void TrackHandle(SharedDownloadSession& shared, lt::torrent_handle const& handle) {
    std::string infoHash = InfoHashString(handle.info_hashes());
    auto existing = std::find_if(shared.handles.begin(), shared.handles.end(), [&](lt::torrent_handle const& candidate) {
        return candidate.is_valid() && InfoHashString(candidate.info_hashes()) == infoHash;
    });

    if (existing == shared.handles.end()) {
        shared.handles.push_back(handle);
    }
}

void MarkPayloadPaused(NSMutableDictionary<NSString *, id> *payload) {
    payload[@"download_rate"] = @(0);
    payload[@"upload_rate"] = @(0);
    payload[@"is_paused"] = @(YES);
    payload[@"is_auto_managed"] = @(NO);
    payload[@"is_forced_start"] = @(NO);
}

BOOL PayloadIsComplete(NSDictionary<NSString *, id> *payload) {
    long long totalWanted = [payload[@"total_wanted"] longLongValue];
    long long totalDone = [payload[@"total_done"] longLongValue];
    return [payload[@"is_seed"] boolValue] || (totalWanted > 0 && totalDone >= totalWanted);
}

void MarkPayloadCompletedStopped(NSMutableDictionary<NSString *, id> *payload) {
    MarkPayloadPaused(payload);
    payload[@"progress"] = @(1);
    payload[@"download_rate"] = @(0);
    payload[@"upload_rate"] = @(0);
    payload[@"num_peers"] = @(0);
    payload[@"num_seeds"] = @(0);
    payload[@"state"] = @"completed";
    payload[@"is_seed"] = @(YES);
}

BOOL StopCompletedTorrentIfNeeded(lt::torrent_handle const& handle,
                                  NSMutableDictionary<NSString *, id> *payload) {
    if (!PayloadIsComplete(payload)) {
        return NO;
    }

    PauseTorrent(handle);
    MarkPayloadCompletedStopped(payload);
    return YES;
}

std::optional<lt::tcp::endpoint> EndpointFromPeer(NSString *peer) {
    NSRange separator = [peer rangeOfString:@":" options:NSBackwardsSearch];
    if (separator.location == NSNotFound || separator.location == 0 || NSMaxRange(separator) >= peer.length) {
        return std::nullopt;
    }

    NSString *host = [peer substringToIndex:separator.location];
    NSString *portString = [peer substringFromIndex:NSMaxRange(separator)];
    int port = portString.intValue;
    if (port <= 0 || port > 65535) {
        return std::nullopt;
    }

    lt::error_code error;
    lt::address address = lt::make_address(StdStringFromNSString(host), error);
    if (error) {
        return std::nullopt;
    }

    return lt::tcp::endpoint(address, static_cast<std::uint16_t>(port));
}

void ConnectPeerIfPresent(lt::torrent_handle& handle, NSString *peer) {
    if (peer == nil) {
        return;
    }

    if (auto endpoint = EndpointFromPeer(peer)) {
        handle.connect_peer(*endpoint);
    }
}

bool AppendLibtorrentAlert(NSMutableArray<NSDictionary<NSString *, id> *> *events, lt::alert *alert) {
    if (auto *listen = lt::alert_cast<lt::listen_succeeded_alert>(alert)) {
        AppendEvent(events, @"listen_succeeded", @{
            @"endpoint": EndpointString(listen->address, listen->port),
            @"port": @(listen->port),
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *listen = lt::alert_cast<lt::listen_failed_alert>(alert)) {
        AppendEvent(events, @"listen_failed", @{
            @"endpoint": EndpointString(listen->address, listen->port),
            @"port": @(listen->port),
            @"listen_interface": StringFromCString(listen->listen_interface()),
            @"message": StringFromStdString(alert->message())
        });
    } else if (auto *ip = lt::alert_cast<lt::external_ip_alert>(alert)) {
        AppendEvent(events, @"external_ip", @{
            @"external_address": AddressString(ip->external_address),
            @"message": StringFromStdString(alert->message())
        });
    } else if (lt::alert_cast<lt::dht_bootstrap_alert>(alert) != nullptr) {
        AppendEvent(events, @"dht_bootstrap", @{
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *announce = lt::alert_cast<lt::tracker_announce_alert>(alert)) {
        AppendEvent(events, @"tracker_announce", @{
            @"tracker_url": StringFromCString(announce->tracker_url()),
            @"endpoint": EndpointString(announce->local_endpoint),
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *reply = lt::alert_cast<lt::tracker_reply_alert>(alert)) {
        AppendEvent(events, @"tracker_reply", @{
            @"tracker_url": StringFromCString(reply->tracker_url()),
            @"endpoint": EndpointString(reply->local_endpoint),
            @"num_peers": @(reply->num_peers),
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *reply = lt::alert_cast<lt::dht_reply_alert>(alert)) {
        AppendEvent(events, @"dht_reply", @{
            @"num_peers": @(reply->num_peers),
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *trackerError = lt::alert_cast<lt::tracker_error_alert>(alert)) {
        AppendEvent(events, @"tracker_error", @{
            @"tracker_url": StringFromCString(trackerError->tracker_url()),
            @"endpoint": EndpointString(trackerError->local_endpoint),
            @"message": StringFromStdString(alert->message())
        });
    } else if (auto *peer = lt::alert_cast<lt::peer_connect_alert>(alert)) {
        AppendEvent(events, @"peer_connected", @{
            @"endpoint": EndpointString(peer->endpoint),
            @"direction": peer->direction == lt::peer_connect_alert::direction_t::in ? @"in" : @"out",
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *peer = lt::alert_cast<lt::peer_disconnected_alert>(alert)) {
        AppendEvent(events, @"peer_disconnected", @{
            @"endpoint": EndpointString(peer->endpoint),
            @"message": StringFromStdString(alert->message())
        });
    } else if (auto *portMap = lt::alert_cast<lt::portmap_alert>(alert)) {
        AppendEvent(events, @"portmap_succeeded", @{
            @"external_port": @(portMap->external_port),
            @"message": StringFromStdString(alert->message())
        });
        return true;
    } else if (auto *portMap = lt::alert_cast<lt::portmap_error_alert>(alert)) {
        AppendEvent(events, @"portmap_failed", @{
            @"message": StringFromStdString(alert->message())
        });
    } else if (static_cast<bool>(alert->category() & lt::alert_category::error)) {
        AppendEvent(events, @"alert", @{@"message": StringFromStdString(alert->message())});
    }

    return false;
}

NSArray<NSDictionary<NSString *, id> *> *DownloadMagnetNative(NSString *magnet,
                                                              NSURL *savePath,
                                                              NSData *resumeData,
                                                              NSTimeInterval timeout,
                                                              BOOL metadataOnly,
                                                              BOOL startImmediately,
                                                              NSString *peer,
                                                              NSError **error) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    if (![fileManager createDirectoryAtURL:savePath withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    lt::add_torrent_params parameters;
    if (auto resumedParameters = AddTorrentParametersFromResumeData(resumeData)) {
        parameters = std::move(*resumedParameters);
    } else {
        lt::error_code parseError;
        parameters = lt::parse_magnet_uri(StdStringFromNSString(magnet), parseError);
        if (parseError) {
            AssignError(error, QBTLibtorrentBridgeErrorInvalidMagnet, StringFromStdString(parseError.message()));
            return nil;
        }
    }

    parameters.save_path = [savePath.path fileSystemRepresentation];
    ApplyStartState(parameters, startImmediately);

    SharedDownloadSession& shared = DownloadSession();
    lt::torrent_handle handle;
    std::string listenInterfaces;
    std::string outgoingInterfaces;
    NSString *startedName = @"";
    {
        std::unique_lock<std::mutex> lock(shared.mutex);
        ApplyPeerExchangePreference(parameters, shared.enablePeerExchange);
        lt::error_code addError;
        handle = shared.session.add_torrent(std::move(parameters), addError);
        if (addError) {
            AssignError(error, QBTLibtorrentBridgeErrorAddTorrentFailed, StringFromStdString(addError.message()));
            return nil;
        }

        TrackHandle(shared, handle);
        ApplyPerTorrentSessionSettings(handle, shared.maximumConnectionsPerTorrent, shared.enablePeerExchange);
        if (startImmediately) {
            StartTorrent(handle, false);
        } else {
            PauseTorrent(handle);
        }
        ConnectPeerIfPresent(handle, peer);
        listenInterfaces = shared.binding.listenInterfaces;
        outgoingInterfaces = shared.binding.outgoingInterfaces;
        startedName = [StatusPayload(handle)[@"name"] copy] ?: @"";
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, startImmediately ? @"started" : @"paused", @{
        @"save_path": savePath.path,
        @"listen_interfaces": StringFromStdString(listenInterfaces),
        @"outgoing_interfaces": StringFromStdString(outgoingInterfaces),
        @"name": startedName
    });

    if (!startImmediately) {
        std::unique_lock<std::mutex> lock(shared.mutex);
        NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
        MarkPayloadPaused(payload);
        AppendEvent(events, @"paused", payload);
        return events;
    }

    Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(static_cast<int>(timeout * 1000));
    Clock::time_point startupDeadline = Clock::now() + std::chrono::seconds(8);
    Clock::time_point nextStatus = Clock::now();
    bool emittedMetadata = false;
    bool observedNetworkStartup = false;

    while (Clock::now() < deadline) {
        {
            std::unique_lock<std::mutex> lock(shared.mutex);
            std::vector<lt::alert *> alerts;
            shared.session.pop_alerts(&alerts);
            for (lt::alert *alert : alerts) {
                if (lt::alert_cast<lt::metadata_received_alert>(alert) != nullptr) {
                    emittedMetadata = true;
                    AppendEvent(events, @"metadata_received", StatusPayload(handle));
                } else if (lt::alert_cast<lt::torrent_finished_alert>(alert) != nullptr) {
                    NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
                    StopCompletedTorrentIfNeeded(handle, payload);
                    AppendEvent(events, @"finished", payload);
                    return events;
                } else {
                    observedNetworkStartup = AppendLibtorrentAlert(events, alert) || observedNetworkStartup;
                }
            }

            NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
            if (!emittedMetadata && [payload[@"has_metadata"] boolValue]) {
                emittedMetadata = true;
                AppendEvent(events, @"metadata_received", payload);
            }

            if (Clock::now() >= nextStatus) {
                AppendEvent(events, @"status", payload);
                nextStatus = Clock::now() + std::chrono::seconds(1);

                if (metadataOnly && [payload[@"has_metadata"] boolValue]) {
                    AppendEvent(events, @"metadata_complete", payload);
                    return events;
                }

                if (StopCompletedTorrentIfNeeded(handle, payload)) {
                    AppendEvent(events, @"finished", payload);
                    return events;
                }

                if (!metadataOnly && (observedNetworkStartup || Clock::now() >= startupDeadline)) {
                    AppendEvent(events, @"session_active", payload);
                    return events;
                }
            }

            ConnectPeerIfPresent(handle, peer);
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
    }

    {
        std::unique_lock<std::mutex> lock(shared.mutex);
        AppendEvent(events, @"timeout", StatusPayload(handle));
    }
    return events;
}

NSArray<NSDictionary<NSString *, id> *> *DownloadTorrentFileNative(NSURL *torrentFile,
                                                                   NSURL *savePath,
                                                                   NSData *resumeData,
                                                                   NSTimeInterval timeout,
                                                                   BOOL startImmediately,
                                                                   NSError **error) {
    (void)timeout;
    NSFileManager *fileManager = NSFileManager.defaultManager;
    if (![fileManager fileExistsAtPath:torrentFile.path]) {
        AssignError(error, QBTLibtorrentBridgeErrorFileSystem, @"The torrent file does not exist.");
        return nil;
    }
    if (![fileManager createDirectoryAtURL:savePath withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    lt::error_code infoError;
    auto torrentInfo = std::make_shared<lt::torrent_info>(std::string([torrentFile.path fileSystemRepresentation]), infoError);
    if (infoError) {
        AssignError(error, QBTLibtorrentBridgeErrorInvalidMagnet, StringFromStdString(infoError.message()));
        return nil;
    }

    lt::add_torrent_params parameters;
    if (auto resumedParameters = AddTorrentParametersFromResumeData(resumeData)) {
        parameters = std::move(*resumedParameters);
        if (!parameters.ti) {
            parameters.ti = torrentInfo;
        }
    } else {
        parameters.ti = torrentInfo;
    }
    parameters.save_path = [savePath.path fileSystemRepresentation];
    ApplyStartState(parameters, startImmediately);

    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);
    ApplyPeerExchangePreference(parameters, shared.enablePeerExchange);
    lt::session& session = shared.session;
    NetworkBinding const& binding = shared.binding;
    lt::error_code addError;
    lt::torrent_handle handle = session.add_torrent(std::move(parameters), addError);
    if (addError) {
        AssignError(error, QBTLibtorrentBridgeErrorAddTorrentFailed, StringFromStdString(addError.message()));
        return nil;
    }

    TrackHandle(shared, handle);
    ApplyPerTorrentSessionSettings(handle, shared.maximumConnectionsPerTorrent, shared.enablePeerExchange);
    if (startImmediately) {
        StartTorrent(handle, false);
    } else {
        PauseTorrent(handle);
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, startImmediately ? @"started" : @"paused", @{
        @"save_path": savePath.path,
        @"listen_interfaces": StringFromStdString(binding.listenInterfaces),
        @"outgoing_interfaces": StringFromStdString(binding.outgoingInterfaces),
        @"name": StatusPayload(handle)[@"name"]
    });

    NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
    AppendEvent(events, @"metadata_received", payload);
    if (StopCompletedTorrentIfNeeded(handle, payload)) {
        AppendEvent(events, @"finished", payload);
        return events;
    }

    AppendEvent(events, @"session_active", payload);
    return events;
}

NSArray<NSDictionary<NSString *, id> *> *ActiveTorrentStatusesNative(NSError **error) {
    (void)error;
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    std::vector<lt::alert *> alerts;
    shared.session.pop_alerts(&alerts);

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    auto iterator = shared.handles.begin();
    while (iterator != shared.handles.end()) {
        lt::torrent_handle& handle = *iterator;
        if (!handle.is_valid()) {
            iterator = shared.handles.erase(iterator);
            continue;
        }

        NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
        if (StopCompletedTorrentIfNeeded(handle, payload)) {
            AppendEvent(events, @"status", payload);
        } else if ([payload[@"is_paused"] boolValue]) {
            MarkPayloadPaused(payload);
            AppendEvent(events, @"status", payload);
        } else {
            AppendEvent(events, @"status", payload);
        }
        ++iterator;
    }

    return events;
}

NSArray<NSDictionary<NSString *, id> *> *SetTorrentPausedNative(NSString *infoHash, BOOL paused, NSError **error) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        AssignError(error, QBTLibtorrentBridgeErrorMissingTorrent, @"The selected torrent is not active in the current libtorrent session.");
        return nil;
    }

    lt::torrent_handle handle = *handleIterator;
    if (!paused) {
        NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
        if (StopCompletedTorrentIfNeeded(handle, payload)) {
            NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
            AppendEvent(events, @"finished", payload);
            return events;
        }
    }

    if (paused) {
        PauseTorrent(handle);
    } else {
        StartTorrent(handle, false);
    }

    NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
    if (paused) {
        MarkPayloadPaused(payload);
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    if (paused) {
        AppendEvent(events, @"paused", payload);
    } else {
        payload[@"is_paused"] = @(NO);
        AppendEvent(events, @"resumed", payload);
    }

    return events;
}

NSArray<NSDictionary<NSString *, id> *> *ForceStartTorrentNative(NSString *infoHash, NSError **error) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        AssignError(error, QBTLibtorrentBridgeErrorMissingTorrent, @"The selected torrent is not active in the current libtorrent session.");
        return nil;
    }

    lt::torrent_handle handle = *handleIterator;
    NSMutableDictionary<NSString *, id> *completedPayload = StatusPayload(handle);
    if (StopCompletedTorrentIfNeeded(handle, completedPayload)) {
        NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
        AppendEvent(events, @"finished", completedPayload);
        return events;
    }

    StartTorrent(handle, true);

    NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
    payload[@"is_paused"] = @(NO);

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, @"resumed", payload);
    return events;
}

NSArray<NSDictionary<NSString *, id> *> *MoveTorrentNative(NSString *infoHash, NSString *queueMove, NSError **error) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        AssignError(error, QBTLibtorrentBridgeErrorMissingTorrent, @"The selected torrent is not active in the current libtorrent session.");
        return nil;
    }

    lt::torrent_handle handle = *handleIterator;
    if ([queueMove isEqualToString:@"top"]) {
        handle.queue_position_top();
    } else if ([queueMove isEqualToString:@"up"]) {
        handle.queue_position_up();
    } else if ([queueMove isEqualToString:@"down"]) {
        handle.queue_position_down();
    } else if ([queueMove isEqualToString:@"bottom"]) {
        handle.queue_position_bottom();
    } else {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, @"Unknown queue move.");
        return nil;
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, @"status", StatusPayload(handle));
    return events;
}

NSArray<NSDictionary<NSString *, id> *> *SetTorrentLimitsNative(
    NSString *infoHash,
    NSInteger downloadLimitBytesPerSecond,
    NSInteger uploadLimitBytesPerSecond,
    NSError **error
) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        AssignError(error, QBTLibtorrentBridgeErrorMissingTorrent, @"The selected torrent is not active in the current libtorrent session.");
        return nil;
    }

    lt::torrent_handle handle = *handleIterator;
    handle.set_download_limit(TorrentLimitFromNSInteger(downloadLimitBytesPerSecond));
    handle.set_upload_limit(TorrentLimitFromNSInteger(uploadLimitBytesPerSecond));

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, @"status", StatusPayload(handle));
    return events;
}

BOOL ApplySessionSettingsNative(
    BOOL allowIncomingConnections,
    NSInteger listenPort,
    BOOL enablePortMapping,
    NSInteger maximumConnections,
    NSInteger maximumConnectionsPerTorrent,
    NSInteger downloadLimitBytesPerSecond,
    NSInteger uploadLimitBytesPerSecond,
    BOOL enableDHT,
    BOOL enableLocalServiceDiscovery,
    BOOL enablePeerExchange,
    BOOL limitUTPRate,
    BOOL includeProtocolOverhead,
    BOOL limitLocalPeerRates,
    NSString *proxyKind,
    NSString *proxyHost,
    NSInteger proxyPort,
    BOOL proxyPeerConnections,
    BOOL proxyHostnames,
    NSInteger connectionSpeed,
    NSInteger requestQueueSize,
    NSString *dhtBootstrapNodes,
    NSError **error
) {
    std::optional<int> proxyType = ProxyTypeFromKind(proxyKind);
    if (!proxyType) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, @"Unknown proxy kind.");
        return NO;
    }

    NSString *trimmedProxyHost = TrimmedString(proxyHost);
    BOOL proxyIsUsable = (*proxyType != lt::settings_pack::none)
        && trimmedProxyHost.length > 0
        && proxyPort > 0
        && proxyPort <= 65535;
    if (!proxyIsUsable) {
        proxyType = lt::settings_pack::none;
        trimmedProxyHost = @"";
        proxyPort = 0;
        proxyPeerConnections = NO;
        proxyHostnames = NO;
    }

    NSString *bootstrapNodes = TrimmedString(dhtBootstrapNodes);
    if (bootstrapNodes.length == 0) {
        bootstrapNodes = @"dht.libtorrent.org:25401,dht.transmissionbt.com:6881,router.bittorrent.com:6881";
    }

    std::string listenInterfaces = ListenInterfacesForPort(allowIncomingConnections ? listenPort : 0);
    BOOL shouldMapPorts = allowIncomingConnections && enablePortMapping;

    lt::settings_pack settings;
    settings.set_bool(lt::settings_pack::enable_dht, enableDHT);
    settings.set_bool(lt::settings_pack::enable_lsd, enableLocalServiceDiscovery);
    settings.set_bool(lt::settings_pack::enable_upnp, shouldMapPorts);
    settings.set_bool(lt::settings_pack::enable_natpmp, shouldMapPorts);
    settings.set_bool(lt::settings_pack::enable_incoming_tcp, allowIncomingConnections);
    settings.set_bool(lt::settings_pack::enable_incoming_utp, allowIncomingConnections);
    settings.set_bool(lt::settings_pack::rate_limit_ip_overhead, includeProtocolOverhead);
    settings.set_str(lt::settings_pack::listen_interfaces, listenInterfaces);
    settings.set_int(lt::settings_pack::connections_limit, UnlimitedLimitFromNSInteger(maximumConnections));
    settings.set_int(lt::settings_pack::download_rate_limit, TorrentLimitFromNSInteger(downloadLimitBytesPerSecond));
    settings.set_int(lt::settings_pack::upload_rate_limit, TorrentLimitFromNSInteger(uploadLimitBytesPerSecond));
    settings.set_int(lt::settings_pack::connection_speed, PositiveSettingFromNSInteger(connectionSpeed, 30));
    settings.set_int(lt::settings_pack::max_out_request_queue, PositiveSettingFromNSInteger(requestQueueSize, 500));
    settings.set_str(lt::settings_pack::dht_bootstrap_nodes, StdStringFromNSString(bootstrapNodes));
    settings.set_int(lt::settings_pack::proxy_type, *proxyType);
    settings.set_str(lt::settings_pack::proxy_hostname, StdStringFromNSString(trimmedProxyHost));
    settings.set_int(lt::settings_pack::proxy_port, static_cast<int>(proxyPort));
    settings.set_bool(lt::settings_pack::proxy_peer_connections, proxyPeerConnections);
    settings.set_bool(lt::settings_pack::proxy_hostnames, proxyHostnames);
    if (*proxyType == lt::settings_pack::none) {
        settings.set_str(lt::settings_pack::proxy_username, "");
        settings.set_str(lt::settings_pack::proxy_password, "");
    }

    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);
    shared.binding = {
        listenInterfaces,
        "",
        static_cast<bool>(allowIncomingConnections),
        static_cast<bool>(shouldMapPorts)
    };
    shared.enablePeerExchange = static_cast<bool>(enablePeerExchange);
    int perTorrentLimit = UnlimitedLimitFromNSInteger(maximumConnectionsPerTorrent);
    shared.maximumConnectionsPerTorrent = perTorrentLimit;
    shared.session.apply_settings(std::move(settings));
    ApplyPeerClassRateFilters(
        shared.session,
        static_cast<bool>(limitUTPRate),
        static_cast<bool>(limitLocalPeerRates)
    );

    for (lt::torrent_handle const& handle : shared.handles) {
        ApplyPerTorrentSessionSettings(handle, perTorrentLimit, enablePeerExchange);
    }

    return YES;
}

NSArray<NSDictionary<NSString *, id> *> *RemoveTorrentNative(NSString *infoHash, BOOL deletingFiles, NSError **error) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        AssignError(error, QBTLibtorrentBridgeErrorMissingTorrent, @"The selected torrent is not active in the current libtorrent session.");
        return nil;
    }

    lt::torrent_handle handle = *handleIterator;
    NSMutableDictionary<NSString *, id> *payload = StatusPayload(handle);
    payload[@"deleting_files"] = @(deletingFiles);

    PauseTorrent(handle);
    shared.handles.erase(handleIterator);

    if (deletingFiles) {
        shared.session.remove_torrent(handle, lt::session_handle::delete_files);
    } else {
        shared.session.remove_torrent(handle, lt::session_handle::delete_partfile);
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, @"removed", payload);
    return events;
}

void WritePayload(NSURL *fileURL, NSUInteger size, NSError **error) {
    NSMutableData *data = [NSMutableData dataWithLength:size];
    auto *bytes = static_cast<std::uint8_t *>(data.mutableBytes);
    std::mt19937 generator(42);
    std::uniform_int_distribution<int> distribution(0, 255);
    for (NSUInteger index = 0; index < size; index += 1) {
        bytes[index] = static_cast<std::uint8_t>(distribution(generator));
    }

    if (![data writeToURL:fileURL options:NSDataWritingAtomic error:error]) {
        throw std::runtime_error("failed to write legal self-test payload");
    }
}

struct CreatedTorrent {
    std::vector<char> encoded;
    std::shared_ptr<lt::torrent_info> info;
    std::string magnet;
    std::string infoHash;
};

CreatedTorrent MakeTorrentForFile(NSURL *fileURL, NSURL *sourceDirectory) {
    lt::file_storage storage;
    lt::add_files(storage, [fileURL.path fileSystemRepresentation]);
    lt::create_torrent torrent(storage, 16 * 1024);

    lt::error_code hashError;
    lt::set_piece_hashes(torrent, [sourceDirectory.path fileSystemRepresentation], hashError);
    if (hashError) {
        throw std::runtime_error(hashError.message());
    }

    lt::entry generated = torrent.generate();
    std::vector<char> encoded;
    lt::bencode(std::back_inserter(encoded), generated);

    lt::error_code infoError;
    auto info = std::make_shared<lt::torrent_info>(encoded.data(), static_cast<int>(encoded.size()), infoError);
    if (infoError) {
        throw std::runtime_error(infoError.message());
    }

    lt::sha1_hash hash = info->info_hash();
    std::string hashBytes(hash.data(), lt::sha1_hash::size());

    return {
        encoded,
        info,
        lt::make_magnet_uri(*info),
        lt::aux::to_hex(hashBytes)
    };
}

int WaitForListenPort(lt::session& session) {
    Clock::time_point deadline = Clock::now() + std::chrono::seconds(10);

    while (Clock::now() < deadline) {
        std::vector<lt::alert *> alerts;
        session.pop_alerts(&alerts);
        for (lt::alert *alert : alerts) {
            if (auto *listen = lt::alert_cast<lt::listen_succeeded_alert>(alert)) {
                if (listen->socket_type == lt::socket_type_t::tcp) {
                    return listen->port;
                }
            }
        }

        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }

    throw std::runtime_error("timed out waiting for libtorrent listen port");
}

NSString *SHA256Hex(NSURL *fileURL, NSError **error) {
    NSData *data = [NSData dataWithContentsOfURL:fileURL options:0 error:error];
    if (data == nil) {
        return nil;
    }

    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, static_cast<CC_LONG>(data.length), digest);

    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int index = 0; index < CC_SHA256_DIGEST_LENGTH; index += 1) {
        [hex appendFormat:@"%02x", digest[index]];
    }
    return hex;
}

NSArray<NSDictionary<NSString *, id> *> *RunSelfTestNative(NSURL *root, NSTimeInterval timeout, NSError **error) {
    NSFileManager *fileManager = NSFileManager.defaultManager;
    NSURL *sourceDirectory = [root URLByAppendingPathComponent:@"source" isDirectory:YES];
    NSURL *downloadDirectory = [root URLByAppendingPathComponent:@"download" isDirectory:YES];
    NSURL *sourceFile = [sourceDirectory URLByAppendingPathComponent:@"legal-self-test.bin" isDirectory:NO];
    NSURL *torrentFile = [root URLByAppendingPathComponent:@"legal-self-test.torrent" isDirectory:NO];

    if (![fileManager createDirectoryAtURL:sourceDirectory withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    if (![fileManager createDirectoryAtURL:downloadDirectory withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    WritePayload(sourceFile, 262144, error);
    CreatedTorrent created = MakeTorrentForFile(sourceFile, sourceDirectory);
    NSData *torrentData = [NSData dataWithBytes:created.encoded.data() length:created.encoded.size()];
    if (![torrentData writeToURL:torrentFile options:NSDataWritingAtomic error:error]) {
        return nil;
    }

    lt::session seedSession = MakeSession(ExplicitNetworkBinding("127.0.0.1:0"));
    lt::add_torrent_params seedParameters;
    seedParameters.ti = created.info;
    seedParameters.save_path = [sourceDirectory.path fileSystemRepresentation];
    MarkTorrentReadyToStart(seedParameters, false);
    lt::error_code seedError;
    lt::torrent_handle seedHandle = seedSession.add_torrent(std::move(seedParameters), seedError);
    if (seedError) {
        AssignError(error, QBTLibtorrentBridgeErrorSelfTestFailed, StringFromStdString(seedError.message()));
        return nil;
    }
    StartTorrent(seedHandle, false);
    int seedPort = WaitForListenPort(seedSession);

    lt::session downloadSession = MakeSession(ExplicitNetworkBinding("127.0.0.1:0"));
    lt::error_code parseError;
    lt::add_torrent_params downloadParameters = lt::parse_magnet_uri(created.magnet, parseError);
    if (parseError) {
        AssignError(error, QBTLibtorrentBridgeErrorSelfTestFailed, StringFromStdString(parseError.message()));
        return nil;
    }
    downloadParameters.save_path = [downloadDirectory.path fileSystemRepresentation];
    MarkTorrentReadyToStart(downloadParameters, false);

    lt::error_code addError;
    lt::torrent_handle downloadHandle = downloadSession.add_torrent(std::move(downloadParameters), addError);
    if (addError) {
        AssignError(error, QBTLibtorrentBridgeErrorSelfTestFailed, StringFromStdString(addError.message()));
        return nil;
    }

    StartTorrent(downloadHandle, false);
    NSString *peer = [NSString stringWithFormat:@"127.0.0.1:%d", seedPort];
    ConnectPeerIfPresent(downloadHandle, peer);

    NSMutableArray<NSDictionary<NSString *, id> *> *events = [NSMutableArray array];
    AppendEvent(events, @"self_test_started", @{
        @"root": root.path,
        @"magnet": StringFromStdString(created.magnet),
        @"info_hash": StringFromStdString(created.infoHash),
        @"peer": peer
    });

    Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(static_cast<int>(timeout * 1000));
    Clock::time_point nextStatus = Clock::now();
    bool emittedMetadata = false;

    while (Clock::now() < deadline) {
        std::vector<lt::alert *> alerts;
        downloadSession.pop_alerts(&alerts);
        for (lt::alert *alert : alerts) {
            if (lt::alert_cast<lt::metadata_received_alert>(alert) != nullptr) {
                emittedMetadata = true;
                AppendEvent(events, @"metadata_received", StatusPayload(downloadHandle));
            } else if (lt::alert_cast<lt::torrent_finished_alert>(alert) != nullptr) {
                AppendEvent(events, @"finished", StatusPayload(downloadHandle));
            } else {
                AppendLibtorrentAlert(events, alert);
            }
        }

        NSMutableDictionary<NSString *, id> *payload = StatusPayload(downloadHandle);
        if (!emittedMetadata && [payload[@"has_metadata"] boolValue]) {
            emittedMetadata = true;
            AppendEvent(events, @"metadata_received", payload);
        }

        if (Clock::now() >= nextStatus) {
            AppendEvent(events, @"status", payload);
            nextStatus = Clock::now() + std::chrono::seconds(1);

            long long totalWanted = [payload[@"total_wanted"] longLongValue];
            long long totalDone = [payload[@"total_done"] longLongValue];
            if ([payload[@"is_seed"] boolValue] || (totalWanted > 0 && totalDone >= totalWanted)) {
                NSURL *downloadedFile = [downloadDirectory URLByAppendingPathComponent:sourceFile.lastPathComponent isDirectory:NO];
                NSString *expected = SHA256Hex(sourceFile, error);
                NSString *actual = SHA256Hex(downloadedFile, error);
                if (expected == nil || actual == nil || ![expected isEqualToString:actual]) {
                    AssignError(error, QBTLibtorrentBridgeErrorSelfTestFailed, @"Downloaded self-test payload did not match the source hash.");
                    return nil;
                }

                AppendEvent(events, @"self_test_finished", @{
                    @"file": downloadedFile.path,
                    @"sha256": actual
                });
                return events;
            }
        }

        ConnectPeerIfPresent(downloadHandle, peer);
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
    }

    AppendEvent(events, @"timeout", StatusPayload(downloadHandle));
    AssignError(error, QBTLibtorrentBridgeErrorTimeout, @"Timed out waiting for libtorrent self-test completion.");
    return nil;
}

} // namespace

@implementation QBTLibtorrentBridge

- (NSArray<NSDictionary<NSString *, id> *> *)downloadMagnet:(NSString *)magnet
                                                    savePath:(NSURL *)savePath
                                                  resumeData:(NSData *)resumeData
                                                     timeout:(NSTimeInterval)timeout
                                                metadataOnly:(BOOL)metadataOnly
                                            startImmediately:(BOOL)startImmediately
                                                        peer:(NSString *)peer
                                                       error:(NSError **)error {
    try {
        return DownloadMagnetNative(magnet, savePath, resumeData, timeout, metadataOnly, startImmediately, peer, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)downloadTorrentFile:(NSURL *)torrentFile
                                                        savePath:(NSURL *)savePath
                                                      resumeData:(NSData *)resumeData
                                                         timeout:(NSTimeInterval)timeout
                                                startImmediately:(BOOL)startImmediately
                                                           error:(NSError **)error {
    try {
        return DownloadTorrentFileNative(torrentFile, savePath, resumeData, timeout, startImmediately, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)activeTorrentStatusesAndReturnError:(NSError **)error {
    try {
        return ActiveTorrentStatusesNative(error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)startTorrentWithInfoHash:(NSString *)infoHash
                                                                error:(NSError **)error {
    try {
        return SetTorrentPausedNative(infoHash, NO, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)pauseTorrentWithInfoHash:(NSString *)infoHash
                                                                error:(NSError **)error {
    try {
        return SetTorrentPausedNative(infoHash, YES, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)removeTorrentWithInfoHash:(NSString *)infoHash
                                                         deletingFiles:(BOOL)deletingFiles
                                                                 error:(NSError **)error {
    try {
        return RemoveTorrentNative(infoHash, deletingFiles, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)forceStartTorrentWithInfoHash:(NSString *)infoHash
                                                                     error:(NSError **)error {
    try {
        return ForceStartTorrentNative(infoHash, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)moveTorrentWithInfoHash:(NSString *)infoHash
                                                           queueMove:(NSString *)queueMove
                                                               error:(NSError **)error {
    try {
        return MoveTorrentNative(infoHash, queueMove, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)setTorrentLimitsWithInfoHash:(NSString *)infoHash
                                          downloadLimitBytesPerSecond:(NSInteger)downloadLimitBytesPerSecond
                                            uploadLimitBytesPerSecond:(NSInteger)uploadLimitBytesPerSecond
                                                                error:(NSError **)error {
    try {
        return SetTorrentLimitsNative(
            infoHash,
            downloadLimitBytesPerSecond,
            uploadLimitBytesPerSecond,
            error
        );
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

- (BOOL)applySessionSettingsWithAllowIncomingConnections:(BOOL)allowIncomingConnections
                                              listenPort:(NSInteger)listenPort
                                       enablePortMapping:(BOOL)enablePortMapping
                                      maximumConnections:(NSInteger)maximumConnections
                             maximumConnectionsPerTorrent:(NSInteger)maximumConnectionsPerTorrent
                     downloadLimitBytesPerSecond:(NSInteger)downloadLimitBytesPerSecond
                       uploadLimitBytesPerSecond:(NSInteger)uploadLimitBytesPerSecond
                                                enableDHT:(BOOL)enableDHT
                             enableLocalServiceDiscovery:(BOOL)enableLocalServiceDiscovery
                                       enablePeerExchange:(BOOL)enablePeerExchange
                                             limitUTPRate:(BOOL)limitUTPRate
                                  includeProtocolOverhead:(BOOL)includeProtocolOverhead
                                      limitLocalPeerRates:(BOOL)limitLocalPeerRates
                                                proxyKind:(NSString *)proxyKind
                                                 proxyHost:(NSString *)proxyHost
                                                 proxyPort:(NSInteger)proxyPort
                                     proxyPeerConnections:(BOOL)proxyPeerConnections
                                           proxyHostnames:(BOOL)proxyHostnames
                                          connectionSpeed:(NSInteger)connectionSpeed
                                         requestQueueSize:(NSInteger)requestQueueSize
                                        dhtBootstrapNodes:(NSString *)dhtBootstrapNodes
                                                    error:(NSError **)error {
    try {
        return ApplySessionSettingsNative(
            allowIncomingConnections,
            listenPort,
            enablePortMapping,
            maximumConnections,
            maximumConnectionsPerTorrent,
            downloadLimitBytesPerSecond,
            uploadLimitBytesPerSecond,
            enableDHT,
            enableLocalServiceDiscovery,
            enablePeerExchange,
            limitUTPRate,
            includeProtocolOverhead,
            limitLocalPeerRates,
            proxyKind,
            proxyHost,
            proxyPort,
            proxyPeerConnections,
            proxyHostnames,
            connectionSpeed,
            requestQueueSize,
            dhtBootstrapNodes,
            error
        );
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return NO;
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)runSelfTestAtRoot:(NSURL *)root
                                                       timeout:(NSTimeInterval)timeout
                                                         error:(NSError **)error {
    try {
        return RunSelfTestNative(root, timeout, error);
    } catch (std::exception const& exception) {
        AssignError(error, QBTLibtorrentBridgeErrorUnexpected, StringFromStdString(exception.what()));
        return nil;
    }
}

@end
