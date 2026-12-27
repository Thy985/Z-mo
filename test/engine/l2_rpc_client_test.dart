import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/l2_rpc_client.dart';

void main() {
  const WorkspaceProject workspace = WorkspaceProject(
    projectId: 'project-1',
    workspacePath: '/data/user/0/com.zcode.mobile/files/zcode-server/.zcode/workspace/default',
  );

  test('createSession 的 workspaceId 用真实路径，且不再携带 host-only 的 cwd', () {
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: 1, token: 't');
    final Map<String, Object?> envelope = client.createSessionEnvelope(
      sessionId: 'sess_1',
      workspace: workspace,
    );
    final Map<String, Object?> payload = envelope['payload']! as Map<String, Object?>;

    expect(payload['workspaceId'], workspace.workspacePath);
    expect(payload.containsKey('cwd'), isFalse);
    expect(payload.containsKey('worktreeCreation'), isFalse);
  });

  test('prepareSession 返回 identity 时优先作为 workspaceId', () {
    const WorkspaceProject remote = WorkspaceProject(
      projectId: 'project-1',
      workspacePath: '/srv/repo',
      workspaceIdentity: 'remote:server:phone:/srv/repo',
    );
    final L2RpcClient client = L2RpcClient(host: '127.0.0.1', port: 1, token: 't');
    final Map<String, Object?> envelope = client.createSessionEnvelope(
      sessionId: 'sess_2',
      workspace: remote,
    );
    final Map<String, Object?> payload = envelope['payload']! as Map<String, Object?>;

    expect(payload['workspaceId'], 'remote:server:phone:/srv/repo');
  });
}
