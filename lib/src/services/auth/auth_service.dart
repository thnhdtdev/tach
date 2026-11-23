import 'package:supabase_flutter/supabase_flutter.dart';

import 'identity_provider.dart';

enum SignInMethod { apple, google, phone, guest }

class SignInException implements Exception {
  const SignInException(this.message);

  final String message;

  @override
  String toString() => 'SignInException: $message';
}

/// Người dùng tự đóng bảng đăng nhập; giao diện không cần báo lỗi.
class SignInCancelled extends SignInException {
  const SignInCancelled() : super('Đã hủy đăng nhập.');
}

/// Xóa tài khoản không thành công, kèm lý do để hiện cho người dùng.
class AccountException implements Exception {
  const AccountException(this.message);

  final String message;

  @override
  String toString() => 'AccountException: $message';
}

abstract interface class AuthService {
  List<SignInMethod> get methods;

  bool get isSignedIn;

  /// Tài khoản khách không có cách đăng nhập lại: đăng xuất là mất tài khoản.
  bool get isGuest;

  /// Các cách mà tài khoản khách có thể liên kết để giữ dữ liệu. Rỗng khi
  /// không phải tài khoản khách.
  List<SignInMethod> get linkMethods;

  /// Ném [SignInException] nếu không đăng nhập được, [SignInCancelled] nếu
  /// người dùng tự hủy.
  Future<void> signIn(SignInMethod method);

  /// Gắn tài khoản Apple hoặc Google vào tài khoản khách đang dùng, giữ nguyên
  /// dữ liệu. Ném như [signIn].
  Future<void> link(SignInMethod method);

  Future<void> signOut();

  /// Xóa vĩnh viễn tài khoản đang đăng nhập rồi đăng xuất. Ném
  /// [AccountException] nếu chưa xóa được.
  Future<void> deleteAccount();
}

class DemoAuthService implements AuthService {
  var _signedIn = false;

  @override
  List<SignInMethod> get methods => const [
    SignInMethod.apple,
    SignInMethod.google,
    SignInMethod.phone,
  ];

  @override
  bool get isSignedIn => _signedIn;

  @override
  bool get isGuest => false;

  @override
  List<SignInMethod> get linkMethods => const [];

  @override
  Future<void> signIn(SignInMethod method) async => _signedIn = true;

  @override
  Future<void> link(SignInMethod method) async {}

  @override
  Future<void> signOut() async => _signedIn = false;

  @override
  Future<void> deleteAccount() async => _signedIn = false;
}

class SupabaseAuthService implements AuthService {
  SupabaseAuthService(this._client, {this.providers = const []});

  static const _offline =
      'Không kết nối được máy chủ. Kiểm tra mạng rồi thử lại.';

  final SupabaseClient _client;
  final List<IdentityProvider> providers;

  @override
  List<SignInMethod> get methods => [
    for (final provider in providers) provider.method,
    SignInMethod.guest,
  ];

  @override
  bool get isSignedIn => _client.auth.currentSession != null;

  @override
  bool get isGuest => _client.auth.currentUser?.isAnonymous ?? false;

  @override
  List<SignInMethod> get linkMethods =>
      isGuest ? [for (final provider in providers) provider.method] : const [];

  @override
  Future<void> signIn(SignInMethod method) async {
    if (method == SignInMethod.guest) {
      await _run(_client.auth.signInAnonymously);
      return;
    }
    final (provider, credential) = await _authenticate(method);
    await _run(
      () => _client.auth.signInWithIdToken(
        provider: provider,
        idToken: credential.idToken,
        nonce: credential.rawNonce,
      ),
    );
  }

  @override
  Future<void> link(SignInMethod method) async {
    final (provider, credential) = await _authenticate(method);
    await _run(
      () => _client.auth.linkIdentityWithIdToken(
        provider: provider,
        idToken: credential.idToken,
        nonce: credential.rawNonce,
      ),
      onRefused:
          'Tài khoản này đã gắn với một tài khoản Tach khác. Chọn tài khoản '
          'khác, hoặc đăng xuất rồi đăng nhập bằng tài khoản đó.',
    );
  }

  Future<(OAuthProvider, IdCredential)> _authenticate(
    SignInMethod method,
  ) async {
    final provider = providers.where((p) => p.method == method).firstOrNull;
    if (provider == null) {
      throw const SignInException('Cách đăng nhập này chưa được bật.');
    }
    final credential = await provider.authenticate();
    if (credential == null) throw const SignInCancelled();
    return (
      method == SignInMethod.apple ? OAuthProvider.apple : OAuthProvider.google,
      credential,
    );
  }

  Future<void> _run(
    Future<Object?> Function() request, {
    String onRefused = 'Máy chủ chưa cho đăng nhập kiểu này. Thử lại sau nhé.',
  }) async {
    try {
      await request();
    } on AuthException catch (error) {
      // Không có mã trạng thái nghĩa là yêu cầu chưa tới được máy chủ.
      throw SignInException(error.statusCode == null ? _offline : onRefused);
    } on Exception {
      throw const SignInException(_offline);
    }
  }

  @override
  Future<void> signOut() async {
    for (final provider in providers) {
      await provider.signOut();
    }
    try {
      await _client.auth.signOut();
    } on Exception {
      // Mất mạng thì phiên trên máy vẫn được xóa; coi như đã đăng xuất.
    }
  }

  @override
  Future<void> deleteAccount() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return;

    // File riêng phải xóa lúc còn quyền, tức trước khi tài khoản mất. Vì vậy
    // hỏi máy chủ trước để không dọn file của một tài khoản rốt cuộc không xóa
    // được.
    await _deletion(() => _client.rpc<void>('ensure_account_deletable'));
    final files = await _privateFiles(userId);
    for (final entry in files.entries) {
      if (entry.value.isEmpty) continue;
      try {
        await _client.storage.from(entry.key).remove(entry.value);
      } on Exception {
        // File sót lại không còn ai mở được sau khi tài khoản mất.
      }
    }
    await _deletion(() => _client.rpc<void>('delete_my_account'));

    for (final provider in providers) {
      await provider.signOut();
    }
    try {
      // Phiên trên máy chủ đã mất theo tài khoản, chỉ cần xóa phiên trên máy.
      await _client.auth.signOut(scope: SignOutScope.local);
    } on Exception {
      // Như trên.
    }
  }

  Future<void> _deletion(Future<void> Function() request) async {
    try {
      await request();
    } on PostgrestException catch (error) {
      throw AccountException(
        error.message.contains('unsettled')
            ? 'Bạn còn khoản chưa sòng phẳng trong một nhóm. Trả hoặc nhận '
                  'đủ rồi mới xóa tài khoản được.'
            : 'Máy chủ chưa xóa được tài khoản. Thử lại sau nhé.',
      );
    } on Exception {
      throw const AccountException(_offline);
    }
  }

  /// Ảnh đại diện và ảnh của các khoản riêng, là những file chỉ thuộc về người
  /// này. Phải tìm trước khi xóa tài khoản, lúc còn quyền đọc.
  Future<Map<String, List<String>>> _privateFiles(String userId) async {
    final files = <String, List<String>>{'avatars': [], 'photos': []};
    try {
      final avatars = await _client.storage.from('avatars').list(path: userId);
      files['avatars'] = [for (final f in avatars) '$userId/${f.name}'];

      final personal = await _client
          .from('groups')
          .select('id')
          .eq('type', 'personal')
          .eq('created_by', userId);
      for (final row in personal) {
        final groupId = row['id'] as String;
        final photos = await _client.storage.from('photos').list(path: groupId);
        files['photos']!.addAll([for (final f in photos) '$groupId/${f.name}']);
      }
    } on Exception {
      // Không liệt kê được thì bỏ qua phần dọn file.
    }
    return files;
  }
}
