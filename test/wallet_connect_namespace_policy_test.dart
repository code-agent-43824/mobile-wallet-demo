import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_wallet_demo/src/walletconnect/reown_wallet_connect_service.dart';
import 'package:mobile_wallet_demo/src/walletconnect/wallet_connect_service.dart';
import 'package:reown_walletkit/reown_walletkit.dart';

void main() {
  test('required TON chains cannot switch the selected account', () {
    const policy = WalletConnectNamespacePolicy();
    const account = 'ton:-3:0QC2w3H-ofk4DSeQynfr5fUiDdiVjxYoi8PGzW9Zd7X-sz0t';
    expect(
      () => policy.build(
        requiredNamespaces: const {
          'ton:-239': RequiredNamespace(methods: ['ton_signData'], events: []),
        },
        optionalNamespaces: const {},
        accounts: const [account],
      ),
      throwsA(
        isA<WalletConnectServiceException>().having(
          (error) => error.message,
          'message',
          contains('ton:-239'),
        ),
      ),
    );
    final namespaces = policy.build(
      requiredNamespaces: const {
        'ton': RequiredNamespace(methods: ['ton_signData'], events: []),
      },
      optionalNamespaces: const {},
      accounts: const [account],
    );
    expect(namespaces['ton']!.chains, ['ton:-3']);
  });

  test('filters unsupported optional chains and methods from approval', () {
    const address = '0x1111111111111111111111111111111111111111';
    final result = const WalletConnectNamespacePolicy().build(
      requiredNamespaces: const <String, RequiredNamespace>{
        'eip155': RequiredNamespace(
          chains: <String>['eip155:1'],
          methods: <String>['eth_sendTransaction'],
          events: <String>['accountsChanged'],
        ),
      },
      optionalNamespaces: const <String, RequiredNamespace>{
        'eip155': RequiredNamespace(
          chains: <String>['eip155:11155111', 'eip155:137'],
          methods: <String>['wallet_getCapabilities', 'wallet_sendCalls'],
          events: <String>['chainChanged'],
        ),
      },
      accounts: const <String>[
        'eip155:1:$address',
        'eip155:11155111:$address',
        'eip155:137:$address',
      ],
    );

    final namespace = result['eip155']!;
    expect(
      namespace.chains,
      containsAll(<String>['eip155:1', 'eip155:11155111']),
    );
    expect(namespace.chains, isNot(contains('eip155:137')));
    expect(
      namespace.methods,
      containsAll(<String>['eth_sendTransaction', 'wallet_getCapabilities']),
    );
    expect(namespace.methods, isNot(contains('wallet_sendCalls')));
    expect(namespace.accounts, hasLength(2));
    expect(namespace.accounts, isNot(contains('eip155:137:$address')));
  });

  test('accepts a dApp that requires its account and chain probes', () {
    const address = '0x1111111111111111111111111111111111111111';
    final result = const WalletConnectNamespacePolicy().build(
      requiredNamespaces: const <String, RequiredNamespace>{
        'eip155': RequiredNamespace(
          chains: <String>['eip155:1'],
          methods: <String>[
            'eth_accounts',
            'eth_requestAccounts',
            'eth_chainId',
            'personal_sign',
          ],
          events: <String>['chainChanged'],
        ),
      },
      optionalNamespaces: const <String, RequiredNamespace>{},
      accounts: const <String>['eip155:1:$address'],
    );

    expect(
      result['eip155']!.methods,
      containsAll(<String>[
        'eth_accounts',
        'eth_requestAccounts',
        'eth_chainId',
      ]),
    );
  });

  test('rejects an unsupported required method instead of advertising it', () {
    expect(
      () => const WalletConnectNamespacePolicy().build(
        requiredNamespaces: const <String, RequiredNamespace>{
          'eip155': RequiredNamespace(
            chains: <String>['eip155:1'],
            methods: <String>['wallet_sendCalls'],
            events: <String>[],
          ),
        },
        optionalNamespaces: const <String, RequiredNamespace>{},
        accounts: const <String>[
          'eip155:1:0x1111111111111111111111111111111111111111',
        ],
      ),
      throwsA(
        isA<WalletConnectServiceException>().having(
          (error) => error.message,
          'message',
          contains('wallet_sendCalls'),
        ),
      ),
    );
  });

  test('approves a dApp that requires the unversioned eth_signTypedData', () {
    final result = const WalletConnectNamespacePolicy().build(
      requiredNamespaces: const <String, RequiredNamespace>{
        'eip155': RequiredNamespace(
          chains: <String>['eip155:11155111'],
          methods: <String>[
            'eth_sendTransaction',
            'personal_sign',
            'eth_signTypedData',
            'eth_signTypedData_v4',
          ],
          events: <String>['chainChanged', 'accountsChanged'],
        ),
      },
      optionalNamespaces: const <String, RequiredNamespace>{},
      accounts: const <String>[
        'eip155:11155111:0x1111111111111111111111111111111111111111',
      ],
    );
    expect(result['eip155']!.methods, contains('eth_signTypedData'));
  });
}
