# IPFS Client Architecture & Workflow

**Document Status**: Production Implementation (November 2025)  
**Component**: `pkgs/ipfs/client.go`  
**Related**: IPFS storage for finalized batches in aggregator component

## Overview

The IPFS client provides storage and retrieval capabilities for finalized batches in the DSV network. It intelligently adapts its upload strategy based on whether it's connecting to a local IPFS node (with `/data/ipfs` mount) or an external IPFS host.

## Architecture Design

### Core Principle

**Local IPFS**: Use `Unixfs().Add()` - IPFS node handles storage efficiently with `/data/ipfs` mount  
**External IPFS**: Use direct HTTP POST - avoids temp files in aggregator container

### Client Structure

```go
type Client struct {
    api        *ipfsApi.HttpApi      // Kubo HTTP API client
    httpClient *http.Client          // Direct HTTP client for external IPFS
    apiURL     string                // API endpoint URL
    isLocal    bool                  // True if connecting to local IPFS node
}
```

## Local vs External Detection

### Detection Logic

The client automatically detects the IPFS host type during initialization:

**Local IPFS Indicators:**
- Hostname: `ipfs:5001` (Docker service name)
- Hostname: `localhost:5001` or `127.0.0.1:5001`
- URL contains: `localhost`, `127.0.0.1`, or `ipfs:`

**External IPFS Indicators:**
- Multiaddr format: `/dns/hostname/tcp/5001`
- Multiaddr format: `/ip4/172.29.0.2/tcp/5001` (non-localhost IPs)
- HTTP URL: `http://remote-hostname:5001`

### Initialization Flow

```go
func NewClient(apiURL string) (*Client, error) {
    // 1. Parse and normalize API URL
    // 2. Detect local vs external based on hostname
    // 3. Create HTTP API client
    // 4. Verify connection with api.Key().Self(ctx)
    // 5. Return configured client
}
```

**Connection Verification:**
- Tests HTTP API connectivity before returning client
- Fails fast if IPFS node is unreachable
- Provides clear error messages for DNS/connectivity issues

## Upload Strategies

### Strategy 1: Local IPFS (`addViaUnixfs`)

**When Used**: `isLocal == true`  
**Method**: `c.api.Unixfs().Add()`

**Rationale:**
- Local IPFS node has `/data/ipfs` volume mounted
- IPFS node handles chunking and storage efficiently
- No temp file concerns in aggregator container
- Leverages IPFS node's native storage capabilities

**Implementation:**
```go
func (c *Client) addViaUnixfs(ctx context.Context, data []byte) (string, error) {
    reader := bytes.NewReader(data)
    
    // Use Unixfs().Add() - IPFS node handles storage
    path, err := c.api.Unixfs().Add(ctx, files.NewReaderFile(reader))
    if err != nil {
        return "", fmt.Errorf("unixfs add failed: %w", err)
    }
    
    // Pin the content
    if err := c.pinCID(ctx, path.String()); err != nil {
        log.WithError(err).Warn("Failed to pin CID, but upload succeeded")
    }
    
    return path.String(), nil
}
```

**Characteristics:**
- Uses Kubo library's `Unixfs().Add()` method
- IPFS node manages temporary files internally
- Efficient for local deployments with shared storage

### Strategy 2: External IPFS (`addViaDirectHTTP`)

**When Used**: `isLocal == false`  
**Method**: Direct HTTP POST to `/api/v0/add`

**Rationale:**
- Avoids temp file creation in aggregator container
- Streams data directly in-memory via `multipart/form-data`
- Prevents "no space left on device" errors
- Works reliably with remote IPFS hosts

**Implementation:**
```go
func (c *Client) addViaDirectHTTP(ctx context.Context, data []byte) (string, error) {
    // Build API endpoint URL
    apiEndpoint := strings.TrimSuffix(c.apiURL, "/") + "/api/v0/add"
    
    // Create multipart form with file data
    var requestBody bytes.Buffer
    writer := multipart.NewWriter(&requestBody)
    
    // Add file field
    fileWriter, err := writer.CreateFormFile("file", "batch.json")
    if err != nil {
        return "", fmt.Errorf("failed to create form file: %w", err)
    }
    
    // Write data directly (in-memory)
    if _, err := fileWriter.Write(data); err != nil {
        return "", fmt.Errorf("failed to write file data: %w", err)
    }
    
    // Add query parameters as form fields
    writer.WriteField("cid-version", "1")
    writer.WriteField("pin", "true")
    writer.WriteField("chunker", "size-262144")
    
    writer.Close()
    
    // Create HTTP request
    req, err := http.NewRequestWithContext(ctx, "POST", apiEndpoint, &requestBody)
    req.Header.Set("Content-Type", writer.FormDataContentType())
    
    // Execute request
    resp, err := c.httpClient.Do(req)
    // ... parse response and return CID
}
```

**Characteristics:**
- Pure HTTP POST with `multipart/form-data`
- No local filesystem interaction
- In-memory streaming prevents disk space issues
- Compatible with any IPFS HTTP API endpoint

## Storage Workflow

### Batch Storage Flow

```
1. Aggregator creates finalized batch
   ↓
2. Marshal batch to JSON
   ↓
3. Call ipfsClient.StoreFinalizedBatch(ctx, batch)
   ↓
4. Client detects local vs external
   ↓
5a. Local: addViaUnixfs() → Unixfs().Add()
5b. External: addViaDirectHTTP() → HTTP POST
   ↓
6. Receive CID from IPFS
   ↓
7. Pin CID (local only, external pins via API)
   ↓
8. Return CID to aggregator
```

### Error Handling

**Connection Errors:**
- DNS resolution failures
- Network connectivity issues
- IPFS node not running
- Clear error messages guide troubleshooting

**Upload Errors:**
- HTTP API failures (external IPFS)
- Local filesystem errors (local IPFS, rare)
- Timeout errors (30s default)
- Detailed error context for debugging

## Configuration

### Environment Variables

**IPFS_HOST** (Required):
- Format: `ipfs:5001` (local) or `/dns/hostname/tcp/5001` (external)
- Default: `localhost:5001`
- Used by: Aggregator component

**IPFS_PATH** (IPFS Service Only):
- Format: `/data/ipfs`
- **NOT set for aggregator** - only for IPFS service container
- Aggregator always uses HTTP API, never local filesystem

### Docker Configuration

**Local IPFS Setup** (`./dsv.sh start --with-ipfs --with-vpa`):
```yaml
services:
  ipfs:
    volumes:
      - /data/ipfs:/data/ipfs  # Mounted storage
    ports:
      - "127.0.0.1:5001:5001"   # API (local only)
      - "0.0.0.0:4001:4001"     # Swarm (all interfaces)
  
  aggregator:
    environment:
      - IPFS_HOST=ipfs:5001     # Local Docker service
```

**External IPFS Setup** (`./dsv.sh start --with-vpa`):
```yaml
services:
  aggregator:
    environment:
      - IPFS_HOST=/dns/ipfs.example.com/tcp/5001  # External host
      # No IPFS service container
```

## Performance Considerations

### Local IPFS
- **Latency**: Low (same Docker network)
- **Throughput**: High (shared storage)
- **Storage**: Efficient (IPFS node manages chunking)
- **Temp Files**: Handled by IPFS node

### External IPFS
- **Latency**: Network-dependent
- **Throughput**: Network bandwidth limited
- **Storage**: No local temp files
- **Memory**: In-memory streaming (efficient)

## Troubleshooting

### Common Issues

**"no space left on device" (External IPFS):**
- **Cause**: Old implementation used `Unixfs().Add()` which created temp files
- **Solution**: Use external IPFS detection → direct HTTP POST (current implementation)
- **Status**: ✅ Fixed in current implementation

**Connection failures:**
- Check IPFS node is running
- Verify DNS resolution works
- Check network connectivity
- Verify `IPFS_HOST` format is correct

**CID retrieval failures:**
- Verify CID format (`/ipfs/Qm...` or `Qm...`)
- Check IPFS node has content pinned
- Verify network connectivity for external IPFS

## Integration Points

### Aggregator Component

**Level 1 Aggregation:**
- Stores finalized batch after combining worker parts
- Uses `ipfsClient.StoreFinalizedBatch()` 
- CID stored in batch metadata

**Level 2 Aggregation:**
- Retrieves batches from IPFS using CIDs
- Uses `ipfsClient.RetrieveFinalizedBatch()`
- Validates merkle roots match

### P2P Gateway

**Broadcast:**
- Includes IPFS CID in finalized batch messages
- Other validators fetch batches via CID

**Receive:**
- Receives CIDs from other validators
- Fetches batch data from IPFS for aggregation

## Future Enhancements

### Potential Improvements

1. **Retry Logic**: Exponential backoff for transient failures
2. **Connection Pooling**: Reuse HTTP connections for external IPFS
3. **Compression**: Compress batch data before upload
4. **Batch Size Limits**: Validate batch size before upload
5. **Metrics**: Track upload latency and success rates

### Phase 4: Data Availability Layer

Future support for pluggable DA layers:
- IPFS (current)
- Celestia
- Filecoin
- AnytrustDA
- Custom DA providers

## References

- **Implementation**: `decentralized-sequencer/pkgs/ipfs/client.go`
- **Usage**: `decentralized-sequencer/cmd/aggregator/main.go`
- **Docker Config**: `decentralized-sequencer/docker-compose.separated.yml`

