//
//  QBTLibtorrentCBridge.cpp
//  QBTSwift
//
//  Created by Jiaxin Pang on 2026/5/6.
//

#include "QBTLibtorrentCBridge.h"

#include <CommonCrypto/CommonDigest.h>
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
#include <cmath>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iomanip>
#include <iterator>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <random>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;

constexpr int QBTDefaultListenPort = 49889;
constexpr int QBTDefaultMaximumConnections = 500;
constexpr int QBTDefaultMaximumConnectionsPerTorrent = 100;

struct JSONValue {
    enum class Kind {
        null,
        boolean,
        integer,
        number,
        string,
        object,
        array
    };

    using Object = std::vector<std::pair<std::string, JSONValue>>;
    using Array = std::vector<JSONValue>;

    Kind kind = Kind::null;
    bool boolValue = false;
    std::int64_t integerValue = 0;
    double numberValue = 0;
    std::string stringValue;
    Object objectValue;
    Array arrayValue;

    JSONValue() = default;
    JSONValue(std::nullptr_t) {}
    JSONValue(bool value) : kind(Kind::boolean), boolValue(value) {}
    JSONValue(int value) : kind(Kind::integer), integerValue(value) {}
    JSONValue(std::int64_t value) : kind(Kind::integer), integerValue(value) {}
    JSONValue(std::uint64_t value) : kind(Kind::integer), integerValue(static_cast<std::int64_t>(std::min<std::uint64_t>(value, static_cast<std::uint64_t>((std::numeric_limits<std::int64_t>::max)())))) {}
    JSONValue(double value) : kind(Kind::number), numberValue(value) {}
    JSONValue(float value) : kind(Kind::number), numberValue(value) {}
    JSONValue(char const *value) : kind(Kind::string), stringValue(value == nullptr ? "" : value) {}
    JSONValue(std::string value) : kind(Kind::string), stringValue(std::move(value)) {}

    static JSONValue object(Object value) {
        JSONValue json;
        json.kind = Kind::object;
        json.objectValue = std::move(value);
        return json;
    }

    static JSONValue array(Array value) {
        JSONValue json;
        json.kind = Kind::array;
        json.arrayValue = std::move(value);
        return json;
    }
};

using JSONObject = JSONValue::Object;
using JSONArray = JSONValue::Array;

struct BridgeFailure : std::runtime_error {
    int32_t code;

    BridgeFailure(int32_t code, std::string const& message)
        : std::runtime_error(message)
        , code(code) {}
};

char *CopyCString(std::string const& string) {
    auto *buffer = static_cast<char *>(std::malloc(string.size() + 1));
    if (buffer == nullptr) {
        return nullptr;
    }
    std::memcpy(buffer, string.data(), string.size());
    buffer[string.size()] = '\0';
    return buffer;
}

QBTLibtorrentBridgeResult Success(JSONArray events) {
    QBTLibtorrentBridgeResult result = {
        QBTLibtorrentBridgeErrorNone,
        nullptr,
        nullptr
    };

    std::string payload;
    payload.reserve(1024);

    auto appendEscapedString = [&](std::string const& value) {
        payload.push_back('"');
        for (unsigned char character : value) {
            switch (character) {
            case '"':
                payload += "\\\"";
                break;
            case '\\':
                payload += "\\\\";
                break;
            case '\b':
                payload += "\\b";
                break;
            case '\f':
                payload += "\\f";
                break;
            case '\n':
                payload += "\\n";
                break;
            case '\r':
                payload += "\\r";
                break;
            case '\t':
                payload += "\\t";
                break;
            default:
                if (character < 0x20) {
                    std::ostringstream escaped;
                    escaped << "\\u" << std::hex << std::setw(4) << std::setfill('0') << static_cast<int>(character);
                    payload += escaped.str();
                } else {
                    payload.push_back(static_cast<char>(character));
                }
            }
        }
        payload.push_back('"');
    };

    std::function<void(JSONValue const&)> appendValue = [&](JSONValue const& value) {
        switch (value.kind) {
        case JSONValue::Kind::null:
            payload += "null";
            break;
        case JSONValue::Kind::boolean:
            payload += value.boolValue ? "true" : "false";
            break;
        case JSONValue::Kind::integer:
            payload += std::to_string(value.integerValue);
            break;
        case JSONValue::Kind::number: {
            if (!std::isfinite(value.numberValue)) {
                payload += "0";
                break;
            }
            std::ostringstream stream;
            stream << std::setprecision(17) << value.numberValue;
            payload += stream.str();
            break;
        }
        case JSONValue::Kind::string:
            appendEscapedString(value.stringValue);
            break;
        case JSONValue::Kind::object: {
            payload.push_back('{');
            bool isFirst = true;
            for (auto const& entry : value.objectValue) {
                if (!isFirst) {
                    payload.push_back(',');
                }
                isFirst = false;
                appendEscapedString(entry.first);
                payload.push_back(':');
                appendValue(entry.second);
            }
            payload.push_back('}');
            break;
        }
        case JSONValue::Kind::array: {
            payload.push_back('[');
            bool isFirst = true;
            for (auto const& item : value.arrayValue) {
                if (!isFirst) {
                    payload.push_back(',');
                }
                isFirst = false;
                appendValue(item);
            }
            payload.push_back(']');
            break;
        }
        }
    };

    appendValue(JSONValue::array(std::move(events)));
    result.payloadJSON = CopyCString(payload);
    return result;
}

QBTLibtorrentBridgeResult Failure(int32_t code, std::string const& message) {
    QBTLibtorrentBridgeResult result = {
        code,
        CopyCString(message),
        nullptr
    };
    return result;
}

std::string StringFromCString(char const *value) {
    return value == nullptr ? "" : std::string(value);
}

std::string Lowercase(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(), [](unsigned char character) {
        return static_cast<char>(std::tolower(character));
    });
    return value;
}

std::string TrimmedString(std::string value) {
    auto isWhitespace = [](unsigned char character) {
        return std::isspace(character) != 0;
    };
    auto begin = std::find_if_not(value.begin(), value.end(), isWhitespace);
    auto end = std::find_if_not(value.rbegin(), value.rend(), isWhitespace).base();
    if (begin >= end) {
        return "";
    }
    return std::string(begin, end);
}

void Set(JSONObject& object, std::string key, JSONValue value) {
    auto existing = std::find_if(object.begin(), object.end(), [&](auto const& entry) {
        return entry.first == key;
    });
    if (existing == object.end()) {
        object.emplace_back(std::move(key), std::move(value));
    } else {
        existing->second = std::move(value);
    }
}

JSONValue const *Find(JSONObject const& object, std::string const& key) {
    auto existing = std::find_if(object.begin(), object.end(), [&](auto const& entry) {
        return entry.first == key;
    });
    return existing == object.end() ? nullptr : &existing->second;
}

bool BoolValue(JSONObject const& object, std::string const& key) {
    JSONValue const *value = Find(object, key);
    return value != nullptr && value->kind == JSONValue::Kind::boolean && value->boolValue;
}

std::int64_t IntegerValue(JSONObject const& object, std::string const& key) {
    JSONValue const *value = Find(object, key);
    if (value == nullptr) {
        return 0;
    }
    if (value->kind == JSONValue::Kind::integer) {
        return value->integerValue;
    }
    if (value->kind == JSONValue::Kind::number) {
        return static_cast<std::int64_t>(value->numberValue);
    }
    return 0;
}

std::string StringValue(JSONObject const& object, std::string const& key) {
    JSONValue const *value = Find(object, key);
    if (value == nullptr || value->kind != JSONValue::Kind::string) {
        return "";
    }
    return value->stringValue;
}

std::string StateName(lt::torrent_status::state_t state) {
    switch (static_cast<int>(state)) {
    case 0:
        return "queued_for_checking";
    case 1:
        return "checking_files";
    case 2:
        return "downloading_metadata";
    case 3:
        return "downloading";
    case 4:
        return "finished";
    case 5:
        return "seeding";
    case 6:
        return "allocating";
    case 7:
        return "checking_resume_data";
    default:
        return "unknown";
    }
}

std::string AddressString(lt::address const& address) {
    return address.to_string();
}

std::string EndpointString(lt::address const& address, int port) {
    if (address.is_v6()) {
        return "[" + AddressString(address) + "]:" + std::to_string(port);
    }
    return AddressString(address) + ":" + std::to_string(port);
}

std::string EndpointString(lt::tcp::endpoint const& endpoint) {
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

std::string Base64Encode(std::vector<char> const& bytes) {
    static char const alphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string encoded;
    encoded.reserve(((bytes.size() + 2) / 3) * 4);

    std::size_t index = 0;
    while (index + 3 <= bytes.size()) {
        auto first = static_cast<unsigned char>(bytes[index++]);
        auto second = static_cast<unsigned char>(bytes[index++]);
        auto third = static_cast<unsigned char>(bytes[index++]);
        encoded.push_back(alphabet[first >> 2]);
        encoded.push_back(alphabet[((first & 0x03) << 4) | (second >> 4)]);
        encoded.push_back(alphabet[((second & 0x0f) << 2) | (third >> 6)]);
        encoded.push_back(alphabet[third & 0x3f]);
    }

    std::size_t remaining = bytes.size() - index;
    if (remaining == 1) {
        auto first = static_cast<unsigned char>(bytes[index]);
        encoded.push_back(alphabet[first >> 2]);
        encoded.push_back(alphabet[(first & 0x03) << 4]);
        encoded += "==";
    } else if (remaining == 2) {
        auto first = static_cast<unsigned char>(bytes[index]);
        auto second = static_cast<unsigned char>(bytes[index + 1]);
        encoded.push_back(alphabet[first >> 2]);
        encoded.push_back(alphabet[((first & 0x03) << 4) | (second >> 4)]);
        encoded.push_back(alphabet[(second & 0x0f) << 2]);
        encoded.push_back('=');
    }

    return encoded;
}

std::optional<std::string> EncodedResumeData(lt::torrent_handle const& handle) {
    if (!handle.is_valid()) {
        return std::nullopt;
    }

    try {
        lt::add_torrent_params parameters = handle.get_resume_data(lt::torrent_handle::save_info_dict);
        std::vector<char> bytes = lt::write_resume_data_buf(parameters);
        if (bytes.empty()) {
            return std::nullopt;
        }
        return Base64Encode(bytes);
    } catch (...) {
        return std::nullopt;
    }
}

void AttachResumeData(JSONObject& payload, lt::torrent_handle const& handle) {
    if (auto resumeData = EncodedResumeData(handle); resumeData && !resumeData->empty()) {
        Set(payload, "resume_data", *resumeData);
    }
}

JSONArray FilePayloads(lt::torrent_handle const& handle, lt::torrent_status const& status) {
    if (!status.has_metadata) {
        return {};
    }

    std::shared_ptr<const lt::torrent_info> torrentInfo = handle.torrent_file();
    if (!torrentInfo) {
        return {};
    }

    lt::file_storage const& storage = torrentInfo->files();
    std::vector<std::int64_t> completedBytes;
    try {
        completedBytes = handle.file_progress();
    } catch (...) {
        completedBytes.clear();
    }

    JSONArray files;
    for (int index = 0; index < storage.num_files(); ++index) {
        lt::file_index_t fileIndex(index);
        std::int64_t size = storage.file_size(fileIndex);
        std::int64_t completed = index < static_cast<int>(completedBytes.size()) ? completedBytes[index] : 0;
        double progress = size > 0 ? static_cast<double>(completed) / static_cast<double>(size) : 1.0;

        JSONObject file;
        Set(file, "path", storage.file_path(fileIndex));
        Set(file, "size_bytes", size);
        Set(file, "completed_bytes", completed);
        Set(file, "progress", std::clamp(progress, 0.0, 1.0));
        Set(file, "priority", "normal");
        files.push_back(JSONValue::object(std::move(file)));
    }

    return files;
}

JSONObject StatusPayload(lt::torrent_status const& status) {
    bool isPaused = static_cast<bool>(status.flags & lt::torrent_flags::paused);
    bool isAutoManaged = static_cast<bool>(status.flags & lt::torrent_flags::auto_managed);

    JSONObject payload;
    Set(payload, "name", status.name);
    Set(payload, "progress", status.progress);
    Set(payload, "download_rate", static_cast<std::int64_t>(status.download_rate));
    Set(payload, "upload_rate", static_cast<std::int64_t>(status.upload_rate));
    Set(payload, "total_done", static_cast<std::int64_t>(status.total_done));
    Set(payload, "total_wanted", static_cast<std::int64_t>(status.total_wanted));
    Set(payload, "num_peers", status.num_peers);
    Set(payload, "num_seeds", status.num_seeds);
    Set(payload, "state", StateName(status.state));
    Set(payload, "is_seed", static_cast<bool>(status.is_seeding));
    Set(payload, "has_metadata", static_cast<bool>(status.has_metadata));
    Set(payload, "is_paused", isPaused);
    Set(payload, "is_auto_managed", isAutoManaged);
    Set(payload, "is_forced_start", !isAutoManaged && !isPaused);
    Set(payload, "queue_position", static_cast<int>(status.queue_position));
    Set(payload, "available_pieces", status.num_pieces);
    Set(payload, "distributed_copies", status.distributed_copies);

    std::string infoHash = InfoHashString(status.info_hashes);
    if (!infoHash.empty()) {
        Set(payload, "info_hash", infoHash);
    }

    if (!status.save_path.empty()) {
        Set(payload, "save_path", status.save_path);
    }

    return payload;
}

JSONObject StatusPayload(lt::torrent_handle const& handle) {
    lt::torrent_status status = CurrentStatus(handle);
    JSONObject payload = StatusPayload(status);
    if (StringValue(payload, "info_hash").empty()) {
        std::string infoHash = InfoHashString(handle.info_hashes());
        if (!infoHash.empty()) {
            Set(payload, "info_hash", infoHash);
        }
    }
    if (status.has_metadata) {
        std::shared_ptr<const lt::torrent_info> torrentInfo = handle.torrent_file();
        if (torrentInfo) {
            Set(payload, "piece_count", torrentInfo->num_pieces());
            Set(payload, "files", JSONValue::array(FilePayloads(handle, status)));
        }
    }
    Set(payload, "download_limit", handle.download_limit());
    Set(payload, "upload_limit", handle.upload_limit());
    Set(payload, "max_connections", handle.max_connections());
    AttachResumeData(payload, handle);
    return payload;
}

void AppendEvent(JSONArray& events, std::string event, JSONObject payload = {}) {
    JSONObject dictionary;
    Set(dictionary, "event", std::move(event));
    for (auto& entry : payload) {
        dictionary.push_back(std::move(entry));
    }
    events.push_back(JSONValue::object(std::move(dictionary)));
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

int TorrentLimitFromInt32(std::int32_t limit) {
    if (limit <= 0) {
        return 0;
    }
    return static_cast<int>(limit);
}

int UnlimitedLimitFromInt32(std::int32_t limit) {
    if (limit <= 0) {
        return -1;
    }
    return static_cast<int>(limit);
}

int PositiveSettingFromInt32(std::int32_t value, int defaultValue) {
    if (value <= 0) {
        return defaultValue;
    }
    return static_cast<int>(value);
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

int ListenPortFromInt32(std::int32_t port) {
    if (port < 0 || port > 65535) {
        return QBTDefaultListenPort;
    }

    return static_cast<int>(port);
}

std::string ListenInterfacesForPort(std::int32_t port) {
    int listenPort = ListenPortFromInt32(port);
    return "0.0.0.0:" + std::to_string(listenPort) + ",[::]:" + std::to_string(listenPort);
}

std::optional<int> ProxyTypeFromKind(std::string kind) {
    std::string normalizedKind = Lowercase(TrimmedString(std::move(kind)));
    if (normalizedKind == "none") {
        return lt::settings_pack::none;
    }
    if (normalizedKind == "http") {
        return lt::settings_pack::http;
    }
    if (normalizedKind == "socks5") {
        return lt::settings_pack::socks5;
    }

    return std::nullopt;
}

std::string NormalizedInfoHash(std::string infoHash) {
    std::string normalized = Lowercase(std::move(infoHash));
    std::string prefix = "btih:";
    if (normalized.rfind(prefix, 0) == 0) {
        return normalized.substr(prefix.size());
    }
    return normalized;
}

std::optional<lt::add_torrent_params> AddTorrentParametersFromResumeData(std::vector<std::uint8_t> const& resumeData) {
    if (resumeData.empty()) {
        return std::nullopt;
    }

    lt::error_code resumeError;
    auto const *bytes = reinterpret_cast<char const *>(resumeData.data());
    lt::add_torrent_params parameters = lt::read_resume_data(
        lt::span<char const>(bytes, resumeData.size()),
        resumeError
    );
    if (resumeError) {
        return std::nullopt;
    }

    return parameters;
}

void ApplyStartState(lt::add_torrent_params& parameters, bool startImmediately) {
    if (startImmediately) {
        MarkTorrentReadyToStart(parameters, false);
    } else {
        parameters.flags |= lt::torrent_flags::paused;
        parameters.flags &= ~lt::torrent_flags::auto_managed;
    }
}

std::vector<lt::torrent_handle>::iterator FindHandle(SharedDownloadSession& shared, std::string const& infoHash) {
    std::string wanted = NormalizedInfoHash(infoHash);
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

void MarkPayloadPaused(JSONObject& payload) {
    Set(payload, "download_rate", 0);
    Set(payload, "upload_rate", 0);
    Set(payload, "is_paused", true);
    Set(payload, "is_auto_managed", false);
    Set(payload, "is_forced_start", false);
}

bool PayloadIsComplete(JSONObject const& payload) {
    std::int64_t totalWanted = IntegerValue(payload, "total_wanted");
    std::int64_t totalDone = IntegerValue(payload, "total_done");
    return BoolValue(payload, "is_seed") || (totalWanted > 0 && totalDone >= totalWanted);
}

void MarkPayloadCompletedStopped(JSONObject& payload) {
    MarkPayloadPaused(payload);
    Set(payload, "progress", 1.0);
    Set(payload, "download_rate", 0);
    Set(payload, "upload_rate", 0);
    Set(payload, "num_peers", 0);
    Set(payload, "num_seeds", 0);
    Set(payload, "state", "completed");
    Set(payload, "is_seed", true);
}

bool StopCompletedTorrentIfNeeded(lt::torrent_handle const& handle,
                                  JSONObject& payload) {
    if (!PayloadIsComplete(payload)) {
        return false;
    }

    PauseTorrent(handle);
    MarkPayloadCompletedStopped(payload);
    return true;
}

std::optional<lt::tcp::endpoint> EndpointFromPeer(std::string const& peer) {
    std::string host;
    std::string portString;

    if (!peer.empty() && peer.front() == '[') {
        std::size_t closingBracket = peer.find(']');
        if (closingBracket == std::string::npos || closingBracket + 2 >= peer.size() || peer[closingBracket + 1] != ':') {
            return std::nullopt;
        }
        host = peer.substr(1, closingBracket - 1);
        portString = peer.substr(closingBracket + 2);
    } else {
        std::size_t separator = peer.rfind(':');
        if (separator == std::string::npos || separator == 0 || separator + 1 >= peer.size()) {
            return std::nullopt;
        }
        host = peer.substr(0, separator);
        portString = peer.substr(separator + 1);
    }

    int port = 0;
    try {
        port = std::stoi(portString);
    } catch (...) {
        return std::nullopt;
    }
    if (port <= 0 || port > 65535) {
        return std::nullopt;
    }

    lt::error_code error;
    lt::address address = lt::make_address(host, error);
    if (error) {
        return std::nullopt;
    }

    return lt::tcp::endpoint(address, static_cast<std::uint16_t>(port));
}

void ConnectPeerIfPresent(lt::torrent_handle& handle, std::optional<std::string> const& peer) {
    if (!peer) {
        return;
    }

    if (auto endpoint = EndpointFromPeer(*peer)) {
        handle.connect_peer(*endpoint);
    }
}

void ConnectPeer(lt::torrent_handle& handle, std::string const& peer) {
    if (auto endpoint = EndpointFromPeer(peer)) {
        handle.connect_peer(*endpoint);
    }
}

bool AppendLibtorrentAlert(JSONArray& events, lt::alert *alert) {
    if (auto *listen = lt::alert_cast<lt::listen_succeeded_alert>(alert)) {
        JSONObject payload;
        Set(payload, "endpoint", EndpointString(listen->address, listen->port));
        Set(payload, "port", listen->port);
        Set(payload, "message", alert->message());
        AppendEvent(events, "listen_succeeded", std::move(payload));
        return true;
    } else if (auto *listen = lt::alert_cast<lt::listen_failed_alert>(alert)) {
        JSONObject payload;
        Set(payload, "endpoint", EndpointString(listen->address, listen->port));
        Set(payload, "port", listen->port);
        Set(payload, "listen_interface", StringFromCString(listen->listen_interface()));
        Set(payload, "message", alert->message());
        AppendEvent(events, "listen_failed", std::move(payload));
    } else if (auto *ip = lt::alert_cast<lt::external_ip_alert>(alert)) {
        JSONObject payload;
        Set(payload, "external_address", AddressString(ip->external_address));
        Set(payload, "message", alert->message());
        AppendEvent(events, "external_ip", std::move(payload));
    } else if (lt::alert_cast<lt::dht_bootstrap_alert>(alert) != nullptr) {
        JSONObject payload;
        Set(payload, "message", alert->message());
        AppendEvent(events, "dht_bootstrap", std::move(payload));
        return true;
    } else if (auto *announce = lt::alert_cast<lt::tracker_announce_alert>(alert)) {
        JSONObject payload;
        Set(payload, "tracker_url", StringFromCString(announce->tracker_url()));
        Set(payload, "endpoint", EndpointString(announce->local_endpoint));
        Set(payload, "message", alert->message());
        AppendEvent(events, "tracker_announce", std::move(payload));
        return true;
    } else if (auto *reply = lt::alert_cast<lt::tracker_reply_alert>(alert)) {
        JSONObject payload;
        Set(payload, "tracker_url", StringFromCString(reply->tracker_url()));
        Set(payload, "endpoint", EndpointString(reply->local_endpoint));
        Set(payload, "num_peers", reply->num_peers);
        Set(payload, "message", alert->message());
        AppendEvent(events, "tracker_reply", std::move(payload));
        return true;
    } else if (auto *reply = lt::alert_cast<lt::dht_reply_alert>(alert)) {
        JSONObject payload;
        Set(payload, "num_peers", reply->num_peers);
        Set(payload, "message", alert->message());
        AppendEvent(events, "dht_reply", std::move(payload));
        return true;
    } else if (auto *trackerError = lt::alert_cast<lt::tracker_error_alert>(alert)) {
        JSONObject payload;
        Set(payload, "tracker_url", StringFromCString(trackerError->tracker_url()));
        Set(payload, "endpoint", EndpointString(trackerError->local_endpoint));
        Set(payload, "message", alert->message());
        AppendEvent(events, "tracker_error", std::move(payload));
    } else if (auto *peer = lt::alert_cast<lt::peer_connect_alert>(alert)) {
        JSONObject payload;
        Set(payload, "endpoint", EndpointString(peer->endpoint));
        Set(payload, "direction", peer->direction == lt::peer_connect_alert::direction_t::in ? "in" : "out");
        Set(payload, "message", alert->message());
        AppendEvent(events, "peer_connected", std::move(payload));
        return true;
    } else if (auto *peer = lt::alert_cast<lt::peer_disconnected_alert>(alert)) {
        JSONObject payload;
        Set(payload, "endpoint", EndpointString(peer->endpoint));
        Set(payload, "message", alert->message());
        AppendEvent(events, "peer_disconnected", std::move(payload));
    } else if (auto *portMap = lt::alert_cast<lt::portmap_alert>(alert)) {
        JSONObject payload;
        Set(payload, "external_port", portMap->external_port);
        Set(payload, "message", alert->message());
        AppendEvent(events, "portmap_succeeded", std::move(payload));
        return true;
    } else if (auto *portMap = lt::alert_cast<lt::portmap_error_alert>(alert)) {
        JSONObject payload;
        Set(payload, "message", alert->message());
        AppendEvent(events, "portmap_failed", std::move(payload));
    } else if (static_cast<bool>(alert->category() & lt::alert_category::error)) {
        JSONObject payload;
        Set(payload, "message", alert->message());
        AppendEvent(events, "alert", std::move(payload));
    }

    return false;
}

void CreateDirectory(std::filesystem::path const& path) {
    std::error_code error;
    std::filesystem::create_directories(path, error);
    if (error) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, error.message());
    }
}

std::vector<std::uint8_t> ResumeBytes(std::uint8_t const *resumeData, std::size_t resumeDataCount) {
    if (resumeData == nullptr || resumeDataCount == 0) {
        return {};
    }
    return std::vector<std::uint8_t>(resumeData, resumeData + resumeDataCount);
}

JSONArray DownloadMagnetNative(std::string const& magnet,
                               std::filesystem::path const& savePath,
                               std::vector<std::uint8_t> const& resumeData,
                               double timeout,
                               bool metadataOnly,
                               bool startImmediately,
                               std::optional<std::string> const& peer) {
    CreateDirectory(savePath);

    lt::add_torrent_params parameters;
    if (auto resumedParameters = AddTorrentParametersFromResumeData(resumeData)) {
        parameters = std::move(*resumedParameters);
    } else {
        lt::error_code parseError;
        parameters = lt::parse_magnet_uri(magnet, parseError);
        if (parseError) {
            throw BridgeFailure(QBTLibtorrentBridgeErrorInvalidMagnet, parseError.message());
        }
    }

    parameters.save_path = savePath.string();
    ApplyStartState(parameters, startImmediately);

    SharedDownloadSession& shared = DownloadSession();
    lt::torrent_handle handle;
    std::string listenInterfaces;
    std::string outgoingInterfaces;
    std::string startedName;
    {
        std::unique_lock<std::mutex> lock(shared.mutex);
        ApplyPeerExchangePreference(parameters, shared.enablePeerExchange);
        lt::error_code addError;
        handle = shared.session.add_torrent(std::move(parameters), addError);
        if (addError) {
            throw BridgeFailure(QBTLibtorrentBridgeErrorAddTorrentFailed, addError.message());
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
        startedName = StringValue(StatusPayload(handle), "name");
    }

    JSONArray events;
    JSONObject startedPayload;
    Set(startedPayload, "save_path", savePath.string());
    Set(startedPayload, "listen_interfaces", listenInterfaces);
    Set(startedPayload, "outgoing_interfaces", outgoingInterfaces);
    Set(startedPayload, "name", startedName);
    AppendEvent(events, startImmediately ? "started" : "paused", std::move(startedPayload));

    if (!startImmediately) {
        std::unique_lock<std::mutex> lock(shared.mutex);
        JSONObject payload = StatusPayload(handle);
        MarkPayloadPaused(payload);
        AppendEvent(events, "paused", std::move(payload));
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
                    AppendEvent(events, "metadata_received", StatusPayload(handle));
                } else if (lt::alert_cast<lt::torrent_finished_alert>(alert) != nullptr) {
                    JSONObject payload = StatusPayload(handle);
                    StopCompletedTorrentIfNeeded(handle, payload);
                    AppendEvent(events, "finished", std::move(payload));
                    return events;
                } else {
                    observedNetworkStartup = AppendLibtorrentAlert(events, alert) || observedNetworkStartup;
                }
            }

            JSONObject payload = StatusPayload(handle);
            if (!emittedMetadata && BoolValue(payload, "has_metadata")) {
                emittedMetadata = true;
                AppendEvent(events, "metadata_received", payload);
            }

            if (Clock::now() >= nextStatus) {
                AppendEvent(events, "status", payload);
                nextStatus = Clock::now() + std::chrono::seconds(1);

                if (metadataOnly && BoolValue(payload, "has_metadata")) {
                    AppendEvent(events, "metadata_complete", std::move(payload));
                    return events;
                }

                if (StopCompletedTorrentIfNeeded(handle, payload)) {
                    AppendEvent(events, "finished", std::move(payload));
                    return events;
                }

                if (!metadataOnly && (observedNetworkStartup || Clock::now() >= startupDeadline)) {
                    AppendEvent(events, "session_active", std::move(payload));
                    return events;
                }
            }

            ConnectPeerIfPresent(handle, peer);
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
    }

    {
        std::unique_lock<std::mutex> lock(shared.mutex);
        AppendEvent(events, "timeout", StatusPayload(handle));
    }
    return events;
}

JSONArray DownloadTorrentFileNative(std::filesystem::path const& torrentFile,
                                    std::filesystem::path const& savePath,
                                    std::vector<std::uint8_t> const& resumeData,
                                    double timeout,
                                    bool startImmediately) {
    (void)timeout;
    if (!std::filesystem::exists(torrentFile)) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, "The torrent file does not exist.");
    }
    CreateDirectory(savePath);

    lt::error_code infoError;
    auto torrentInfo = std::make_shared<lt::torrent_info>(torrentFile.string(), infoError);
    if (infoError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorInvalidMagnet, infoError.message());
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
    parameters.save_path = savePath.string();
    ApplyStartState(parameters, startImmediately);

    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);
    ApplyPeerExchangePreference(parameters, shared.enablePeerExchange);
    lt::session& session = shared.session;
    NetworkBinding const& binding = shared.binding;
    lt::error_code addError;
    lt::torrent_handle handle = session.add_torrent(std::move(parameters), addError);
    if (addError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorAddTorrentFailed, addError.message());
    }

    TrackHandle(shared, handle);
    ApplyPerTorrentSessionSettings(handle, shared.maximumConnectionsPerTorrent, shared.enablePeerExchange);
    if (startImmediately) {
        StartTorrent(handle, false);
    } else {
        PauseTorrent(handle);
    }

    JSONArray events;
    JSONObject startedPayload;
    Set(startedPayload, "save_path", savePath.string());
    Set(startedPayload, "listen_interfaces", binding.listenInterfaces);
    Set(startedPayload, "outgoing_interfaces", binding.outgoingInterfaces);
    Set(startedPayload, "name", StringValue(StatusPayload(handle), "name"));
    AppendEvent(events, startImmediately ? "started" : "paused", std::move(startedPayload));

    JSONObject payload = StatusPayload(handle);
    AppendEvent(events, "metadata_received", payload);
    if (StopCompletedTorrentIfNeeded(handle, payload)) {
        AppendEvent(events, "finished", std::move(payload));
        return events;
    }

    AppendEvent(events, "session_active", std::move(payload));
    return events;
}

JSONArray ActiveTorrentStatusesNative() {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    std::vector<lt::alert *> alerts;
    shared.session.pop_alerts(&alerts);

    JSONArray events;
    auto iterator = shared.handles.begin();
    while (iterator != shared.handles.end()) {
        lt::torrent_handle& handle = *iterator;
        if (!handle.is_valid()) {
            iterator = shared.handles.erase(iterator);
            continue;
        }

        JSONObject payload = StatusPayload(handle);
        if (StopCompletedTorrentIfNeeded(handle, payload)) {
            AppendEvent(events, "status", std::move(payload));
        } else if (BoolValue(payload, "is_paused")) {
            MarkPayloadPaused(payload);
            AppendEvent(events, "status", std::move(payload));
        } else {
            AppendEvent(events, "status", std::move(payload));
        }
        ++iterator;
    }

    return events;
}

JSONArray SetTorrentPausedNative(std::string const& infoHash, bool paused) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorMissingTorrent, "The selected torrent is not active in the current libtorrent session.");
    }

    lt::torrent_handle handle = *handleIterator;
    if (!paused) {
        JSONObject payload = StatusPayload(handle);
        if (StopCompletedTorrentIfNeeded(handle, payload)) {
            JSONArray events;
            AppendEvent(events, "finished", std::move(payload));
            return events;
        }
    }

    if (paused) {
        PauseTorrent(handle);
    } else {
        StartTorrent(handle, false);
    }

    JSONObject payload = StatusPayload(handle);
    if (paused) {
        MarkPayloadPaused(payload);
    }

    JSONArray events;
    if (paused) {
        AppendEvent(events, "paused", std::move(payload));
    } else {
        Set(payload, "is_paused", false);
        AppendEvent(events, "resumed", std::move(payload));
    }

    return events;
}

JSONArray ForceStartTorrentNative(std::string const& infoHash) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorMissingTorrent, "The selected torrent is not active in the current libtorrent session.");
    }

    lt::torrent_handle handle = *handleIterator;
    JSONObject completedPayload = StatusPayload(handle);
    if (StopCompletedTorrentIfNeeded(handle, completedPayload)) {
        JSONArray events;
        AppendEvent(events, "finished", std::move(completedPayload));
        return events;
    }

    StartTorrent(handle, true);

    JSONObject payload = StatusPayload(handle);
    Set(payload, "is_paused", false);

    JSONArray events;
    AppendEvent(events, "resumed", std::move(payload));
    return events;
}

JSONArray MoveTorrentNative(std::string const& infoHash, std::string const& queueMove) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorMissingTorrent, "The selected torrent is not active in the current libtorrent session.");
    }

    lt::torrent_handle handle = *handleIterator;
    if (queueMove == "top") {
        handle.queue_position_top();
    } else if (queueMove == "up") {
        handle.queue_position_up();
    } else if (queueMove == "down") {
        handle.queue_position_down();
    } else if (queueMove == "bottom") {
        handle.queue_position_bottom();
    } else {
        throw BridgeFailure(QBTLibtorrentBridgeErrorUnexpected, "Unknown queue move.");
    }

    JSONArray events;
    AppendEvent(events, "status", StatusPayload(handle));
    return events;
}

JSONArray SetTorrentLimitsNative(
    std::string const& infoHash,
    std::int32_t downloadLimitBytesPerSecond,
    std::int32_t uploadLimitBytesPerSecond
) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorMissingTorrent, "The selected torrent is not active in the current libtorrent session.");
    }

    lt::torrent_handle handle = *handleIterator;
    handle.set_download_limit(TorrentLimitFromInt32(downloadLimitBytesPerSecond));
    handle.set_upload_limit(TorrentLimitFromInt32(uploadLimitBytesPerSecond));

    JSONArray events;
    AppendEvent(events, "status", StatusPayload(handle));
    return events;
}

void ApplySessionSettingsNative(QBTLibtorrentSessionSettings bridgeSettings) {
    std::optional<int> proxyType = ProxyTypeFromKind(StringFromCString(bridgeSettings.proxyKind));
    if (!proxyType) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorUnexpected, "Unknown proxy kind.");
    }

    std::string trimmedProxyHost = TrimmedString(StringFromCString(bridgeSettings.proxyHost));
    bool proxyIsUsable = (*proxyType != lt::settings_pack::none)
        && !trimmedProxyHost.empty()
        && bridgeSettings.proxyPort > 0
        && bridgeSettings.proxyPort <= 65535;
    if (!proxyIsUsable) {
        proxyType = lt::settings_pack::none;
        trimmedProxyHost = "";
        bridgeSettings.proxyPort = 0;
        bridgeSettings.proxyPeerConnections = false;
        bridgeSettings.proxyHostnames = false;
    }

    std::string bootstrapNodes = TrimmedString(StringFromCString(bridgeSettings.dhtBootstrapNodes));
    if (bootstrapNodes.empty()) {
        bootstrapNodes = "dht.libtorrent.org:25401,dht.transmissionbt.com:6881,router.bittorrent.com:6881";
    }

    std::string listenInterfaces = ListenInterfacesForPort(bridgeSettings.allowIncomingConnections ? bridgeSettings.listenPort : 0);
    bool shouldMapPorts = bridgeSettings.allowIncomingConnections && bridgeSettings.enablePortMapping;

    lt::settings_pack settings;
    settings.set_bool(lt::settings_pack::enable_dht, bridgeSettings.enableDHT);
    settings.set_bool(lt::settings_pack::enable_lsd, bridgeSettings.enableLocalServiceDiscovery);
    settings.set_bool(lt::settings_pack::enable_upnp, shouldMapPorts);
    settings.set_bool(lt::settings_pack::enable_natpmp, shouldMapPorts);
    settings.set_bool(lt::settings_pack::enable_incoming_tcp, bridgeSettings.allowIncomingConnections);
    settings.set_bool(lt::settings_pack::enable_incoming_utp, bridgeSettings.allowIncomingConnections);
    settings.set_bool(lt::settings_pack::rate_limit_ip_overhead, bridgeSettings.includeProtocolOverhead);
    settings.set_str(lt::settings_pack::listen_interfaces, listenInterfaces);
    settings.set_int(lt::settings_pack::connections_limit, UnlimitedLimitFromInt32(bridgeSettings.maximumConnections));
    settings.set_int(lt::settings_pack::download_rate_limit, TorrentLimitFromInt32(bridgeSettings.downloadLimitBytesPerSecond));
    settings.set_int(lt::settings_pack::upload_rate_limit, TorrentLimitFromInt32(bridgeSettings.uploadLimitBytesPerSecond));
    settings.set_int(lt::settings_pack::connection_speed, PositiveSettingFromInt32(bridgeSettings.connectionSpeed, 30));
    settings.set_int(lt::settings_pack::max_out_request_queue, PositiveSettingFromInt32(bridgeSettings.requestQueueSize, 500));
    settings.set_str(lt::settings_pack::dht_bootstrap_nodes, bootstrapNodes);
    settings.set_int(lt::settings_pack::proxy_type, *proxyType);
    settings.set_str(lt::settings_pack::proxy_hostname, trimmedProxyHost);
    settings.set_int(lt::settings_pack::proxy_port, static_cast<int>(bridgeSettings.proxyPort));
    settings.set_bool(lt::settings_pack::proxy_peer_connections, bridgeSettings.proxyPeerConnections);
    settings.set_bool(lt::settings_pack::proxy_hostnames, bridgeSettings.proxyHostnames);
    if (*proxyType == lt::settings_pack::none) {
        settings.set_str(lt::settings_pack::proxy_username, "");
        settings.set_str(lt::settings_pack::proxy_password, "");
    }

    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);
    shared.binding = {
        listenInterfaces,
        "",
        bridgeSettings.allowIncomingConnections,
        shouldMapPorts
    };
    shared.enablePeerExchange = bridgeSettings.enablePeerExchange;
    int perTorrentLimit = UnlimitedLimitFromInt32(bridgeSettings.maximumConnectionsPerTorrent);
    shared.maximumConnectionsPerTorrent = perTorrentLimit;
    shared.session.apply_settings(std::move(settings));
    ApplyPeerClassRateFilters(
        shared.session,
        bridgeSettings.limitUTPRate,
        bridgeSettings.limitLocalPeerRates
    );

    for (lt::torrent_handle const& handle : shared.handles) {
        ApplyPerTorrentSessionSettings(handle, perTorrentLimit, bridgeSettings.enablePeerExchange);
    }
}

JSONArray RemoveTorrentNative(std::string const& infoHash, bool deletingFiles) {
    SharedDownloadSession& shared = DownloadSession();
    std::unique_lock<std::mutex> lock(shared.mutex);

    auto handleIterator = FindHandle(shared, infoHash);
    if (handleIterator == shared.handles.end()) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorMissingTorrent, "The selected torrent is not active in the current libtorrent session.");
    }

    lt::torrent_handle handle = *handleIterator;
    JSONObject payload = StatusPayload(handle);
    Set(payload, "deleting_files", deletingFiles);

    PauseTorrent(handle);
    shared.handles.erase(handleIterator);

    if (deletingFiles) {
        shared.session.remove_torrent(handle, lt::session_handle::delete_files);
    } else {
        shared.session.remove_torrent(handle, lt::session_handle::delete_partfile);
    }

    JSONArray events;
    AppendEvent(events, "removed", std::move(payload));
    return events;
}

void WritePayload(std::filesystem::path const& filePath, std::size_t size) {
    CreateDirectory(filePath.parent_path());
    std::ofstream output(filePath, std::ios::binary | std::ios::trunc);
    if (!output) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, "failed to write legal self-test payload");
    }

    std::mt19937 generator(42);
    std::uniform_int_distribution<int> distribution(0, 255);
    std::vector<std::uint8_t> bytes(size);
    for (std::size_t index = 0; index < size; index += 1) {
        bytes[index] = static_cast<std::uint8_t>(distribution(generator));
    }
    output.write(reinterpret_cast<char const *>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
    if (!output) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, "failed to write legal self-test payload");
    }
}

struct CreatedTorrent {
    std::vector<char> encoded;
    std::shared_ptr<lt::torrent_info> info;
    std::string magnet;
    std::string infoHash;
};

CreatedTorrent MakeTorrentForFile(std::filesystem::path const& filePath, std::filesystem::path const& sourceDirectory) {
    lt::file_storage storage;
    lt::add_files(storage, filePath.string());
    lt::create_torrent torrent(storage, 16 * 1024);

    lt::error_code hashError;
    lt::set_piece_hashes(torrent, sourceDirectory.string(), hashError);
    if (hashError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, hashError.message());
    }

    lt::entry generated = torrent.generate();
    std::vector<char> encoded;
    lt::bencode(std::back_inserter(encoded), generated);

    lt::error_code infoError;
    auto info = std::make_shared<lt::torrent_info>(encoded.data(), static_cast<int>(encoded.size()), infoError);
    if (infoError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, infoError.message());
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

    throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, "timed out waiting for libtorrent listen port");
}

std::string SHA256Hex(std::filesystem::path const& filePath) {
    std::ifstream input(filePath, std::ios::binary);
    if (!input) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, "failed to read self-test payload");
    }
    std::vector<unsigned char> data {
        std::istreambuf_iterator<char>(input),
        std::istreambuf_iterator<char>()
    };

    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.data(), static_cast<CC_LONG>(data.size()), digest);

    std::ostringstream hex;
    hex << std::hex << std::setfill('0');
    for (unsigned char byte : digest) {
        hex << std::setw(2) << static_cast<int>(byte);
    }
    return hex.str();
}

JSONArray RunSelfTestNative(std::filesystem::path const& root, double timeout) {
    std::filesystem::path sourceDirectory = root / "source";
    std::filesystem::path downloadDirectory = root / "download";
    std::filesystem::path sourceFile = sourceDirectory / "legal-self-test.bin";
    std::filesystem::path torrentFile = root / "legal-self-test.torrent";

    CreateDirectory(sourceDirectory);
    CreateDirectory(downloadDirectory);

    WritePayload(sourceFile, 262144);
    CreatedTorrent created = MakeTorrentForFile(sourceFile, sourceDirectory);
    {
        std::ofstream torrentOutput(torrentFile, std::ios::binary | std::ios::trunc);
        if (!torrentOutput) {
            throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, "failed to write legal self-test torrent");
        }
        torrentOutput.write(created.encoded.data(), static_cast<std::streamsize>(created.encoded.size()));
        if (!torrentOutput) {
            throw BridgeFailure(QBTLibtorrentBridgeErrorFileSystem, "failed to write legal self-test torrent");
        }
    }

    lt::session seedSession = MakeSession(ExplicitNetworkBinding("127.0.0.1:0"));
    lt::add_torrent_params seedParameters;
    seedParameters.ti = created.info;
    seedParameters.save_path = sourceDirectory.string();
    MarkTorrentReadyToStart(seedParameters, false);
    lt::error_code seedError;
    lt::torrent_handle seedHandle = seedSession.add_torrent(std::move(seedParameters), seedError);
    if (seedError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, seedError.message());
    }
    StartTorrent(seedHandle, false);
    int seedPort = WaitForListenPort(seedSession);

    lt::session downloadSession = MakeSession(ExplicitNetworkBinding("127.0.0.1:0"));
    lt::error_code parseError;
    lt::add_torrent_params downloadParameters = lt::parse_magnet_uri(created.magnet, parseError);
    if (parseError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, parseError.message());
    }
    downloadParameters.save_path = downloadDirectory.string();
    MarkTorrentReadyToStart(downloadParameters, false);

    lt::error_code addError;
    lt::torrent_handle downloadHandle = downloadSession.add_torrent(std::move(downloadParameters), addError);
    if (addError) {
        throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, addError.message());
    }

    StartTorrent(downloadHandle, false);
    std::string peer = "127.0.0.1:" + std::to_string(seedPort);
    ConnectPeer(downloadHandle, peer);

    JSONArray events;
    JSONObject startedPayload;
    Set(startedPayload, "root", root.string());
    Set(startedPayload, "magnet", created.magnet);
    Set(startedPayload, "info_hash", created.infoHash);
    Set(startedPayload, "peer", peer);
    AppendEvent(events, "self_test_started", std::move(startedPayload));

    Clock::time_point deadline = Clock::now() + std::chrono::milliseconds(static_cast<int>(timeout * 1000));
    Clock::time_point nextStatus = Clock::now();
    bool emittedMetadata = false;

    while (Clock::now() < deadline) {
        std::vector<lt::alert *> alerts;
        downloadSession.pop_alerts(&alerts);
        for (lt::alert *alert : alerts) {
            if (lt::alert_cast<lt::metadata_received_alert>(alert) != nullptr) {
                emittedMetadata = true;
                AppendEvent(events, "metadata_received", StatusPayload(downloadHandle));
            } else if (lt::alert_cast<lt::torrent_finished_alert>(alert) != nullptr) {
                AppendEvent(events, "finished", StatusPayload(downloadHandle));
            } else {
                AppendLibtorrentAlert(events, alert);
            }
        }

        JSONObject payload = StatusPayload(downloadHandle);
        if (!emittedMetadata && BoolValue(payload, "has_metadata")) {
            emittedMetadata = true;
            AppendEvent(events, "metadata_received", payload);
        }

        if (Clock::now() >= nextStatus) {
            AppendEvent(events, "status", payload);
            nextStatus = Clock::now() + std::chrono::seconds(1);

            std::int64_t totalWanted = IntegerValue(payload, "total_wanted");
            std::int64_t totalDone = IntegerValue(payload, "total_done");
            if (BoolValue(payload, "is_seed") || (totalWanted > 0 && totalDone >= totalWanted)) {
                std::filesystem::path downloadedFile = downloadDirectory / sourceFile.filename();
                std::string expected = SHA256Hex(sourceFile);
                std::string actual = SHA256Hex(downloadedFile);
                if (expected != actual) {
                    throw BridgeFailure(QBTLibtorrentBridgeErrorSelfTestFailed, "Downloaded self-test payload did not match the source hash.");
                }

                JSONObject finishedPayload;
                Set(finishedPayload, "file", downloadedFile.string());
                Set(finishedPayload, "sha256", actual);
                AppendEvent(events, "self_test_finished", std::move(finishedPayload));
                return events;
            }
        }

        ConnectPeer(downloadHandle, peer);
        std::this_thread::sleep_for(std::chrono::milliseconds(200));
    }

    AppendEvent(events, "timeout", StatusPayload(downloadHandle));
    throw BridgeFailure(QBTLibtorrentBridgeErrorTimeout, "Timed out waiting for libtorrent self-test completion.");
}

template<typename Body>
QBTLibtorrentBridgeResult RunBridge(Body body) {
    try {
        return Success(body());
    } catch (BridgeFailure const& failure) {
        return Failure(failure.code, failure.what());
    } catch (std::exception const& exception) {
        return Failure(QBTLibtorrentBridgeErrorUnexpected, exception.what());
    } catch (...) {
        return Failure(QBTLibtorrentBridgeErrorUnexpected, "libtorrent bridge failed.");
    }
}

} // namespace

QBTLibtorrentBridgeResult qbt_libtorrent_download_magnet(
    const char *magnet,
    const char *savePath,
    const uint8_t *resumeData,
    size_t resumeDataCount,
    double timeout,
    bool metadataOnly,
    bool startImmediately,
    const char *peer
) {
    return RunBridge([&] {
        std::optional<std::string> peerString;
        if (peer != nullptr) {
            peerString = StringFromCString(peer);
        }
        return DownloadMagnetNative(
            StringFromCString(magnet),
            std::filesystem::path(StringFromCString(savePath)),
            ResumeBytes(resumeData, resumeDataCount),
            timeout,
            metadataOnly,
            startImmediately,
            peerString
        );
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_download_torrent_file(
    const char *torrentFile,
    const char *savePath,
    const uint8_t *resumeData,
    size_t resumeDataCount,
    double timeout,
    bool startImmediately
) {
    return RunBridge([&] {
        return DownloadTorrentFileNative(
            std::filesystem::path(StringFromCString(torrentFile)),
            std::filesystem::path(StringFromCString(savePath)),
            ResumeBytes(resumeData, resumeDataCount),
            timeout,
            startImmediately
        );
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_active_torrent_statuses(void) {
    return RunBridge([] {
        return ActiveTorrentStatusesNative();
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_start_torrent(const char *infoHash) {
    return RunBridge([&] {
        return SetTorrentPausedNative(StringFromCString(infoHash), false);
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_pause_torrent(const char *infoHash) {
    return RunBridge([&] {
        return SetTorrentPausedNative(StringFromCString(infoHash), true);
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_remove_torrent(const char *infoHash, bool deletingFiles) {
    return RunBridge([&] {
        return RemoveTorrentNative(StringFromCString(infoHash), deletingFiles);
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_force_start_torrent(const char *infoHash) {
    return RunBridge([&] {
        return ForceStartTorrentNative(StringFromCString(infoHash));
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_move_torrent(const char *infoHash, const char *queueMove) {
    return RunBridge([&] {
        return MoveTorrentNative(StringFromCString(infoHash), StringFromCString(queueMove));
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_set_torrent_limits(
    const char *infoHash,
    int32_t downloadLimitBytesPerSecond,
    int32_t uploadLimitBytesPerSecond
) {
    return RunBridge([&] {
        return SetTorrentLimitsNative(
            StringFromCString(infoHash),
            downloadLimitBytesPerSecond,
            uploadLimitBytesPerSecond
        );
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_apply_session_settings(QBTLibtorrentSessionSettings settings) {
    return RunBridge([&] {
        ApplySessionSettingsNative(settings);
        return JSONArray {};
    });
}

QBTLibtorrentBridgeResult qbt_libtorrent_run_self_test(const char *root, double timeout) {
    return RunBridge([&] {
        return RunSelfTestNative(std::filesystem::path(StringFromCString(root)), timeout);
    });
}

void qbt_libtorrent_bridge_result_destroy(QBTLibtorrentBridgeResult result) {
    std::free(result.message);
    std::free(result.payloadJSON);
}
