# The nightly backup on node1, through the AppRole `backup`: a Raft snapshot and nothing
# else. The snapshot is encrypted by Vault's own keys and then by the backup passphrase.
path "sys/storage/raft/snapshot" { capabilities = ["read"] }
