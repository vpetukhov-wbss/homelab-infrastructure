# The owner's administration, through the userpass login `vpetukhov` (roadmap M7).
# Everything day-to-day work needs. A lost admin identity is replaced with generate-root
# and the paper unseal key (docs/runbooks/vault-init.md), not with a standing root token.

path "sys/health"                 { capabilities = ["read", "sudo"] }
path "sys/key-status"             { capabilities = ["read"] }
path "sys/seal"                   { capabilities = ["update", "sudo"] }
path "sys/rotate"                 { capabilities = ["update", "sudo"] }
path "sys/capabilities"           { capabilities = ["create", "update"] }
path "sys/capabilities-self"      { capabilities = ["create", "update"] }
path "sys/tools/*"                { capabilities = ["update"] }

path "sys/policies/acl"           { capabilities = ["list"] }
path "sys/policies/acl/*"         { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }

path "sys/auth"                   { capabilities = ["read"] }
path "sys/auth/*"                 { capabilities = ["create", "read", "update", "delete", "sudo"] }
path "auth/*"                     { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }

path "sys/mounts"                 { capabilities = ["read"] }
path "sys/mounts/*"               { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }
path "secret/*"                   { capabilities = ["create", "read", "update", "patch", "delete", "list"] }

path "identity/*"                 { capabilities = ["create", "read", "update", "delete", "list"] }
path "sys/leases/*"               { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }

path "sys/audit"                  { capabilities = ["read", "sudo"] }
path "sys/audit/*"                { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }

# Snapshots, restores and the Raft cluster itself.
path "sys/storage/raft/*"         { capabilities = ["create", "read", "update", "delete", "list", "sudo"] }
