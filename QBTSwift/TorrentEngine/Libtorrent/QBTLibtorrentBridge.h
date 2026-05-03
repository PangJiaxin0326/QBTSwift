#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_NAME(LibtorrentNativeBridge)
@interface QBTLibtorrentBridge : NSObject

- (nullable NSArray<NSDictionary<NSString *, id> *> *)downloadMagnet:(NSString *)magnet
                                                              savePath:(NSURL *)savePath
                                                            resumeData:(nullable NSData *)resumeData
                                                               timeout:(NSTimeInterval)timeout
                                                          metadataOnly:(BOOL)metadataOnly
                                                       startImmediately:(BOOL)startImmediately
                                                                   peer:(nullable NSString *)peer
                                                                  error:(NSError **)error NS_SWIFT_NAME(downloadMagnet(_:savePath:resumeData:timeout:metadataOnly:startImmediately:peer:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)downloadTorrentFile:(NSURL *)torrentFile
                                                                  savePath:(NSURL *)savePath
                                                                resumeData:(nullable NSData *)resumeData
                                                                   timeout:(NSTimeInterval)timeout
                                                          startImmediately:(BOOL)startImmediately
                                                                     error:(NSError **)error NS_SWIFT_NAME(downloadTorrentFile(_:savePath:resumeData:timeout:startImmediately:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)activeTorrentStatusesAndReturnError:(NSError **)error NS_SWIFT_NAME(activeTorrentStatuses());

- (nullable NSArray<NSDictionary<NSString *, id> *> *)startTorrentWithInfoHash:(NSString *)infoHash
                                                                         error:(NSError **)error NS_SWIFT_NAME(startTorrent(infoHash:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)pauseTorrentWithInfoHash:(NSString *)infoHash
                                                                         error:(NSError **)error NS_SWIFT_NAME(pauseTorrent(infoHash:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)removeTorrentWithInfoHash:(NSString *)infoHash
                                                                  deletingFiles:(BOOL)deletingFiles
                                                                          error:(NSError **)error NS_SWIFT_NAME(removeTorrent(infoHash:deletingFiles:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)forceStartTorrentWithInfoHash:(NSString *)infoHash
                                                                               error:(NSError **)error NS_SWIFT_NAME(forceStartTorrent(infoHash:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)moveTorrentWithInfoHash:(NSString *)infoHash
                                                                    queueMove:(NSString *)queueMove
                                                                        error:(NSError **)error NS_SWIFT_NAME(moveTorrent(infoHash:queueMove:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)setTorrentLimitsWithInfoHash:(NSString *)infoHash
                                                   downloadLimitBytesPerSecond:(NSInteger)downloadLimitBytesPerSecond
                                                     uploadLimitBytesPerSecond:(NSInteger)uploadLimitBytesPerSecond
                                                                         error:(NSError **)error NS_SWIFT_NAME(setTorrentLimits(infoHash:downloadLimitBytesPerSecond:uploadLimitBytesPerSecond:));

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
                                                    error:(NSError **)error NS_SWIFT_NAME(applySessionSettings(allowIncomingConnections:listenPort:enablePortMapping:maximumConnections:maximumConnectionsPerTorrent:downloadLimitBytesPerSecond:uploadLimitBytesPerSecond:enableDHT:enableLocalServiceDiscovery:enablePeerExchange:limitUTPRate:includeProtocolOverhead:limitLocalPeerRates:proxyKind:proxyHost:proxyPort:proxyPeerConnections:proxyHostnames:connectionSpeed:requestQueueSize:dhtBootstrapNodes:));

- (nullable NSArray<NSDictionary<NSString *, id> *> *)runSelfTestAtRoot:(NSURL *)root
                                                                 timeout:(NSTimeInterval)timeout
                                                                   error:(NSError **)error NS_SWIFT_NAME(runSelfTest(root:timeout:));

@end

NS_ASSUME_NONNULL_END
