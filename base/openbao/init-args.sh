#!/bin/sh
# Prints the extra -config flag that turns on self-initialization (init.hcl),
# or nothing. Called from the server's command line (values/openbao.yaml).
#
# Only one node may initialize a cluster. A node with the initialize stanza
# that hasn't joined a cluster within Raft's election timeout bootstraps a
# new one of its own, so if every pod had it, openbao-1 and openbao-2 could
# each start a separate cluster instead of joining openbao-0. So: only
# openbao-0, and only when no other node is already part of an initialized
# cluster (openbao-0 replaced with an empty volume must join, not start over).
# On a node whose own storage is initialized the stanza does nothing anyway.
case "$HOSTNAME" in
  *-0) ;;
  *) exit 0 ;;
esac
base=${HOSTNAME%-0}
for peer in "$base-1" "$base-2"; do
  if bao status -format=json -address="http://$peer.$base-internal:8200" 2>/dev/null |
      grep -q '"initialized": true'; then
    exit 0
  fi
done
echo "-config=/openbao/selfinit/init.hcl"
