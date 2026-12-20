# Convert the Spire Reborn v16.4.3

## Torrent downloads recover when peers disconnect

### Fixed

- Torrents keep their progress while waiting for the last pieces. When a peer reconnects or another peer has those pieces, the download continues without restarting the task.
- Tracker timeouts and peer connection limits keep background network activity in check during long downloads, especially on slower computers.
- DHT peer discovery limits its queue when many routing entries expire together, keeping long-running downloads responsive.
- Pausing, resuming, or stopping a torrent releases pending work cleanly. If the download folder stops accepting writes, the torrent pauses so you can resume it when the folder is writable again.
- A progress update that was still saving can no longer undo a pause or stop.

### Player improvements

- Volume leveling measures perceived loudness and true peaks in local files to reduce jumps between quiet and loud songs.
- Video controls and seek times have clearer contrast over bright scenes.
