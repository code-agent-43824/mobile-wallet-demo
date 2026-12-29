import com.sparrowwallet.drongo.KeyPurpose;
import com.sparrowwallet.drongo.Network;
import com.sparrowwallet.drongo.address.Address;
import com.sparrowwallet.drongo.protocol.*;
import com.sparrowwallet.drongo.psbt.PSBT;
import com.sparrowwallet.drongo.wallet.Wallet;
import com.sparrowwallet.drongo.wallet.WalletNode;
import com.sparrowwallet.hummingbird.URDecoder;
import com.sparrowwallet.hummingbird.UREncoder;
import com.sparrowwallet.hummingbird.registry.CryptoAccount;
import com.sparrowwallet.hummingbird.registry.CryptoPSBT;
import com.sparrowwallet.sparrow.io.Descriptor;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;

public final class SparrowRoundTrip {
    static void require(boolean condition) {
        if (!condition) throw new IllegalStateException("Mismatch");
    }

    static Wallet read(Path dir, String file) throws Exception {
        try (var stream = Files.newInputStream(dir.resolve(file))) {
            var wallet = new Descriptor().importWallet(stream, null);
            require(wallet.isValid() && wallet.getKeystores().size() == 1);
            require(!wallet.getKeystores().get(0).hasPrivateKey());
            return wallet;
        }
    }

    static void run(Path dir, boolean verify, int version) throws Exception {
        var wallet = read(dir, "receive");
        var key = wallet.getKeystores().get(0);
        var account = (CryptoAccount) URDecoder.decode(Files.readString(dir.resolve("account"))).decodeFromRegistry();
        var pub = key.getExtendedPublicKey().getKey();
        require(account.getOutputDescriptors().size() == 2);
        require(account.getOutputDescriptors().stream().filter(output ->
            Arrays.equals(output.getHdKey().getKey(), pub.getPubKey()) &&
            Arrays.equals(output.getHdKey().getChainCode(), pub.getChainCode())).count() == 1);
        var from = new WalletNode(wallet, KeyPurpose.RECEIVE, 7);
        var change = new WalletNode(wallet, KeyPurpose.CHANGE, 3);
        require(from.getAddress().toString().equals(Files.readString(dir.resolve("from"))));
        require(change.getAddress().toString().equals(Files.readString(dir.resolve("to"))));
        var changeWallet = read(dir, "change");
        require(change.getAddress().equals(new WalletNode(changeWallet, KeyPurpose.CHANGE, 3).getAddress()));

        // Spend a fictional, unbroadcast funding transaction.
        var funding = new Transaction();
        funding.addInput(Sha256Hash.wrap("dd".repeat(32)), 0, new Script(new byte[0]));
        funding.addOutput(50000, from.getAddress());
        var tx = new Transaction();
        tx.addInput(funding.getTxId(), 0, new Script(new byte[0]));
        tx.addOutput(30000, Address.fromString("tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx"));
        tx.addOutput(19800, change.getAddress());
        var request = new PSBT(tx);
        var input = request.getPsbtInputs().get(0);
        input.setNonWitnessUtxo(funding);
        if (from.getAddress().toString().startsWith("tb1")) {
            input.setWitnessUtxo(funding.getOutputs().get(0));
        }
        input.getDerivedPublicKeys().put(key.getPubKey(from), key.getDerivation(KeyPurpose.RECEIVE, 7));
        request.getPsbtOutputs().get(1).getDerivedPublicKeys()
            .put(key.getPubKey(change), key.getDerivation(KeyPurpose.CHANGE, 3));
        // File > Save PSBT in Sparrow 2.5.7 emits v0 even for a v2 input.
        request.convertVersion(version);
        require(request.getFee() == 200);
        String suffix = "-v" + version;
        if (!verify) {
            var ur = new CryptoPSBT(request.serialize()).toUR();
            Files.writeString(dir.resolve("request" + suffix), UREncoder.encode(ur));
            return;
        }
        var response = (CryptoPSBT) URDecoder.decode(Files.readString(dir.resolve("response" + suffix))).decodeFromRegistry();
        var signed = new PSBT(response.getPsbt());
        require((signed.getVersion() == null ? 0 : signed.getVersion()) == version);
        require(signed.getTransaction().getTxId().equals(tx.getTxId()));
        require(signed.getFee() == 200 && signed.isSigned());
        require(signed.getPsbtInputs().get(0).getPartialSignature(key.getPubKey(from)) != null);
        signed.verifySignatures();
        request.combine(signed);
        request.verifySignatures();
        wallet.finalise(request);
        require(request.isFinalized());
        require(request.extractTransaction().getTxId().toString().equals(Files.readString(dir.resolve("txid" + suffix))));
    }

    public static void main(String[] args) throws Exception {
        Network.set(Network.TESTNET4);
        for (int i = 0; i < 4; i++) {
            for (int version : new int[]{0, 2}) {
                run(Path.of(args[0], Integer.toString(i)), args[1].equals("verify"), version);
                System.out.println("SPARROW_OK");
            }
        }
    }
}
