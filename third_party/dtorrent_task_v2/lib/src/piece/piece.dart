import 'dart:collection';
import 'dart:typed_data';

import '../peer/protocol/peer.dart';
import '../utils.dart';
import '../torrent/torrent_version.dart';
import '../torrent/merkle_tree.dart';
import 'piece_hasher.dart';

class Piece {
  final String hashString;

  /// Torrent version for this piece (v1 uses SHA-1, v2 uses SHA-256)
  final TorrentVersion? version;

  final int byteLength;

  final int index;
  // the offset of the piece from the start of the torrent block
  final int offset;
  // the offseted end position relative to the torrent block
  int get end => offset + byteLength;

  Uint8List? _block;

  final Set<Peer> _availablePeers = <Peer>{};
  Set<Peer> get availablePeers => _availablePeers;

  Queue<int>? _subPiecesQueue;

  // pieces that are in memory
  final Set<int> _inMemorySubPieces = <int>{};

  // pieces that were written to disk
  bool _onDisk = false;

  final int _subPiecesCount;

  int get subPiecesCount => _subPiecesCount;
  // Last piece may have a different length
  final int _subPieceSize;
  int get subPieceSize => _subPieceSize;

  bool _flushed = false;

  bool get flushed => _flushed;

  Piece(this.hashString, this.index, this.byteLength, this.offset,
      {int requestLength = DEFAULT_REQUEST_LENGTH,
      bool isComplete = false,
      TorrentVersion? version})
      : version = version ?? TorrentVersion.v1,
        _subPieceSize = requestLength,
        _subPiecesCount = (byteLength + requestLength - 1) ~/ requestLength {
    if (requestLength <= 0) {
      throw Exception('Request length should bigger than zero');
    }
    if (requestLength > DEFAULT_REQUEST_LENGTH) {
      throw Exception('Request length should smaller than 16kb');
    }
    _onDisk = isComplete;
    _flushed = isComplete;
  }

  void init() {
    if (flushed || isDisposed) return;
    _block ??= Uint8List(byteLength);
  }

  int calculateLastDownloadedByte(int start) => _onDisk ? end : start;

  bool get isDownloading {
    if (subPiecesCount == 0) return false;
    if (isCompletelyDownloaded) return false;
    if (isCompleted) return false;
    return haveAvailableSubPiece();
  }

  Queue<int> get subPieceQueue => _subPiecesQueue ??= Queue.of(
        _onDisk ? const <int>[] : Iterable<int>.generate(_subPiecesCount),
      );

  double get completed {
    if (subPiecesCount == 0) return 0;
    return _onDisk ? 1 : 0;
  }

  bool haveAvailableSubPiece() {
    return availableSubPieceCount > 0;
  }

  int get availablePeersCount => _availablePeers.length;

  int get availableSubPieceCount {
    if (_onDisk || isDisposed) return 0;
    return _subPiecesQueue?.length ?? _subPiecesCount;
  }
  // means the pieces are completely validated and on the disk.

  bool get isCompletelyWritten {
    if (subPiecesCount == 0) return false;
    return _onDisk;
  }

  // means the pieces are completely in memory but not validated or written to disk
  bool get isCompletelyDownloaded {
    if (subPiecesCount == 0) return false;
    return _inMemorySubPieces.length == subPiecesCount;
  }

  // the piece is completed whether it's in the memory or disk
  bool get isCompleted => isCompletelyDownloaded || isCompletelyWritten;

  ///
  /// SubPiece download completed.
  ///
  /// Put the subpiece into the _writingSubPieces queue and mark it as completed.
  /// If the subpiece has already been marked, return false; if it hasn't been marked
  /// yet, mark it as completed and return true.
  bool subPieceReceived(int begin, List<int> block) {
    init();
    _block?.setRange(begin, begin + block.length, block);
    var subindex = begin ~/ DEFAULT_REQUEST_LENGTH;
    subPieceQueue.remove(subindex);
    return _inMemorySubPieces.add(subindex);
  }

  bool writeComplete() {
    _onDisk = true;
    _inMemorySubPieces.clear();
    _subPiecesQueue = null;
    clearAvailablePeer();
    return true;
  }

  ///
  /// Whether the sub-piece [subIndex] is still available.
  ///
  /// When a sub-piece is popped from the stack for download or if the sub-piece has already been downloaded,
  /// the piece is considered to no longer contain that sub-piece.
  bool containsSubpiece(int subIndex) {
    return subPieceQueue.contains(subIndex);
  }

  bool containsAvailablePeer(Peer peer) {
    return _availablePeers.contains(peer);
  }

  bool removeSubpiece(int subIndex) {
    return subPieceQueue.remove(subIndex);
  }

  bool addAvailablePeer(Peer peer) {
    return !isCompleted && _availablePeers.add(peer);
  }

  bool removeAvailablePeer(Peer peer) {
    return _availablePeers.remove(peer);
  }

  void clearAvailablePeer() {
    _availablePeers.clear();
  }

  int? popSubPiece() {
    if (subPieceQueue.isNotEmpty) return subPieceQueue.removeFirst();
    return null;
  }

  bool pushSubPiece(int subIndex) {
    if (_onDisk ||
        isDisposed ||
        subPieceQueue.contains(subIndex) ||
        _inMemorySubPieces.contains(subIndex)) {
      return false;
    }
    subPieceQueue.addFirst(subIndex);
    return true;
  }

  int? popLastSubPiece() {
    if (subPieceQueue.isNotEmpty) return subPieceQueue.removeLast();
    return null;
  }

  bool pushSubPieceLast(int index) {
    if (_onDisk ||
        isDisposed ||
        subPieceQueue.contains(index) ||
        _inMemorySubPieces.contains(index)) {
      return false;
    }
    subPieceQueue.addLast(index);
    return true;
  }

  bool pushSubPieceBack(int index) {
    if (subPieceQueue.contains(index)) return false;
    _inMemorySubPieces.remove(index);
    subPieceQueue.addLast(index);
    return true;
  }

  /// Expected piece hash from piece layers (for v2)
  Uint8List? _expectedPieceHash;

  /// Set expected piece hash from piece layers (for v2 validation)
  void setExpectedPieceHash(Uint8List hash) {
    if (hash.length == 32) {
      _expectedPieceHash = hash;
    }
  }

  bool validatePiece() {
    if (_block == null ||
        _block!.length < byteLength ||
        !isCompletelyDownloaded) {
      throw Exception("Piece is cleared");
    }

    // For v2, use Merkle tree validation if piece hash is available
    if (version == TorrentVersion.v2 && _expectedPieceHash != null) {
      final valid =
          MerkleTreeHelper.validatePiece(_block!, _expectedPieceHash!);
      if (!valid) {
        for (var subPiece in {..._inMemorySubPieces}) {
          pushSubPieceBack(subPiece);
        }
      }
      return valid;
    }

    // Use appropriate hash algorithm based on version (v1 or fallback)
    final hashAlgo = TorrentVersionHelper.getHashAlgorithm(version!);
    var digest = hashAlgo.convert(_block!);
    var valid = digest.toString() == hashString;
    if (!valid) {
      for (var subPiece in {..._inMemorySubPieces}) {
        pushSubPieceBack(subPiece);
      }
    }
    return valid;
  }

  /// Checks the piece's hash as [validatePiece] does, on a background
  /// isolate: the isolate running the download (an app's UI isolate) goes
  /// on meanwhile.
  Future<bool> validatePieceInBackground() async {
    final block = _block;
    if (block == null || block.length < byteLength || !isCompletelyDownloaded) {
      throw Exception("Piece is cleared");
    }
    final bool valid;
    if (version == TorrentVersion.v2 && _expectedPieceHash != null) {
      valid = _sameBytes(
          await PieceHasher.instance.sha256(block), _expectedPieceHash!);
    } else if (version == TorrentVersion.v2) {
      valid = _hex(await PieceHasher.instance.sha256(block)) == hashString;
    } else {
      // v1 and hybrid, as TorrentVersionHelper.getHashAlgorithm.
      valid = _hex(await PieceHasher.instance.sha1(block)) == hashString;
    }
    if (!identical(block, _block)) throw Exception("Piece is cleared");
    if (!valid) {
      for (var subPiece in {..._inMemorySubPieces}) {
        pushSubPieceBack(subPiece);
      }
    }
    return valid;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _hex(Uint8List bytes) {
    final out = StringBuffer();
    for (final b in bytes) {
      out.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return out.toString();
  }

  /// The piece's bytes, handed over for writing to disk: the piece lets go
  /// of them, so they are not copied.
  Uint8List? flush() {
    if (_block == null || _flushed) return null;
    var flushed = _block!;
    _block = null;
    _flushed = true;
    return flushed;
  }

  void retryDownload() {
    _onDisk = false;
    _flushed = false;
    _inMemorySubPieces.clear();
    _subPiecesQueue = null;
    _block = null;
  }

  bool _disposed = false;

  bool get isDisposed => _disposed;

  void dispose() {
    if (isDisposed) return;
    _disposed = true;
    _availablePeers.clear();
    _inMemorySubPieces.clear();
    _subPiecesQueue = null;
    _block = null;
  }

  @override
  int get hashCode => hashString.hashCode;

  @override
  bool operator ==(other) {
    if (other is Piece) {
      return other.hashString == hashString;
    }
    return false;
  }
}
