# What a new OpenBao cluster starts with, applied by OpenBao itself on the
# first start of empty storage (self-initialization), then never again. There
# is no `bao operator init`: no root token to keep, no unseal keys to hand out.
# The static seal (values/openbao.yaml) unseals it, and the requests below run
# with a root token that is revoked when they finish.
#
# Every secret value is generated here, inside OpenBao ({{ random 32 }}), and
# never exists anywhere else: not in git, not in a script, not in CI.
#
# Changing this file changes nothing on a running cluster: it only runs once.
# Change a live cluster through the API (scripts/bao.sh), and change this file
# too so that the next new cluster matches.

initialize "mounts" {
  # The platform's static secrets, one KV entry per ExternalSecret key.
  request "kv" {
    operation = "update"
    path      = "sys/mounts/platform"
    data = {
      type        = "kv"
      description = "Platform secrets, read by External Secrets"
      options     = { version = "2" }
    }
  }
  # Short-lived database logins (see initialize "database").
  request "database" {
    operation = "update"
    path      = "sys/mounts/database"
    data = {
      type        = "database"
      description = "Short-lived Postgres users for tenants"
    }
  }
}

initialize "auth" {
  # Workloads log in with their ServiceAccount token. OpenBao checks it with
  # the TokenReview API, using its own ServiceAccount (the chart binds it to
  # system:auth-delegator) and the cluster CA mounted in its pod.
  request "enable-kubernetes" {
    operation = "update"
    path      = "sys/auth/kubernetes"
    data      = { type = "kubernetes" }
  }
  request "kubernetes-config" {
    operation = "update"
    path      = "auth/kubernetes/config"
    data      = { kubernetes_host = "https://kubernetes.default.svc" }
  }

  # One policy per consumer, from base/openbao/policies.
  request "policy-external-secrets" {
    operation = "update"
    path      = "sys/policies/acl/external-secrets"
    data = {
      policy = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/policy-external-secrets.hcl" }
    }
  }
  request "policy-tenant-demo" {
    operation = "update"
    path      = "sys/policies/acl/tenant-demo"
    data = {
      policy = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/policy-tenant-demo.hcl" }
    }
  }
  request "policy-oidc-setup" {
    operation = "update"
    path      = "sys/policies/acl/oidc-setup"
    data = {
      policy = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/policy-oidc-setup.hcl" }
    }
  }
  request "policy-developer" {
    operation = "update"
    path      = "sys/policies/acl/developer"
    data = {
      policy = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/policy-developer.hcl" }
    }
  }
  request "policy-operator" {
    operation = "update"
    path      = "sys/policies/acl/operator"
    data = {
      policy = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/policy-operator.hcl" }
    }
  }

  # Which ServiceAccount gets which policy. A role binds exact names and
  # namespaces: a pod in another namespace with the same ServiceAccount name
  # gets nothing.
  request "role-external-secrets" {
    operation = "update"
    path      = "auth/kubernetes/role/external-secrets"
    data = {
      bound_service_account_names      = ["external-secrets"]
      bound_service_account_namespaces = ["external-secrets"]
      token_policies                   = ["external-secrets"]
      token_ttl                        = "1h"
      token_max_ttl                    = "4h"
    }
  }
  request "role-tenant-demo" {
    operation = "update"
    path      = "auth/kubernetes/role/tenant-demo"
    data = {
      bound_service_account_names      = ["demo-secrets"]
      bound_service_account_namespaces = ["demo"]
      token_policies                   = ["tenant-demo"]
      token_ttl                        = "1h"
      token_max_ttl                    = "4h"
    }
  }
  # The Job that sets up "Sign in with Keycloak" once Keycloak is up
  # (base/openbao-oidc). It can't be done here: OpenBao checks Keycloak's
  # discovery document when the OIDC config is written, and Keycloak starts
  # after OpenBao.
  request "role-oidc-setup" {
    operation = "update"
    path      = "auth/kubernetes/role/oidc-setup"
    data = {
      bound_service_account_names      = ["openbao-oidc-setup"]
      bound_service_account_namespaces = ["openbao"]
      token_policies                   = ["oidc-setup"]
      token_ttl                        = "10m"
      token_max_ttl                    = "10m"
    }
  }
  request "role-operator" {
    operation = "update"
    path      = "auth/kubernetes/role/operator"
    data = {
      bound_service_account_names      = ["openbao-admin"]
      bound_service_account_namespaces = ["openbao"]
      token_policies                   = ["operator"]
      token_ttl                        = "15m"
      token_max_ttl                    = "1h"
    }
  }
}

initialize "secrets" {
  # The values the ExternalSecrets in base/secrets and base/tenants read.
  # Staging and prod keep these in AWS Secrets Manager under the same names.
  request "grafana-admin" {
    operation = "update"
    path      = "platform/data/grafana-admin"
    data = {
      data = {
        admin-user     = "admin"
        admin-password = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
      }
    }
  }
  request "keycloak-admin" {
    operation = "update"
    path      = "platform/data/keycloak-admin"
    data = {
      data = {
        username = "admin"
        password = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
      }
    }
  }
  # OIDC client secrets, and oauth2-proxy's cookie secret (which must be 16,
  # 24 or 32 bytes).
  request "sso-clients" {
    operation = "update"
    path      = "platform/data/sso-clients"
    data = {
      data = {
        argocd              = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        grafana             = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        oauth2-proxy        = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        oauth2-proxy-cookie = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        rancher             = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        openbao             = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        open-webui          = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
      }
    }
  }
  # The AI assistant add-on (base/ai/config/open-webui-env.yaml). Open WebUI's
  # session key and the Grafana MCP server's caller token are generated; the model provider's key and Outline's URL and
  # key are external, so they start empty and a person sets them
  # (scripts/bao.sh kv patch platform/ai llm-api-key=-). Created on every
  # cluster, used only where the add-on runs.
  request "ai" {
    operation = "update"
    path      = "platform/data/ai"
    data = {
      data = {
        webui-secret-key = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        # What Open WebUI sends to the Grafana MCP server as a bearer token.
        grafana-mcp-caller-token = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
        # The model provider's OpenAI-compatible base URL; empty means
        # https://api.openai.com/v1 (base/ai/config/open-webui-env.yaml).
        llm-base-url     = ""
        llm-api-key      = ""
        outline-url      = ""
        outline-api-key  = ""
      }
    }
  }
  # The demo users' passwords (scripts/bao.sh kv get platform/sso-users).
  request "sso-users" {
    operation = "update"
    path      = "platform/data/sso-users"
    data = {
      data = {
        platform-admin = { eval_source = "template", eval_type = "string", template = "{{ random 24 }}" }
        developer      = { eval_source = "template", eval_type = "string", template = "{{ random 24 }}" }
      }
    }
  }
  # S3 credentials shared by SeaweedFS and Velero on dev.
  request "backup-s3" {
    operation = "update"
    path      = "platform/data/backup-s3"
    data = {
      data = {
        access_key = { eval_source = "template", eval_type = "string", template = "{{ random 20 }}" }
        secret_key = { eval_source = "template", eval_type = "string", template = "{{ random 40 }}" }
      }
    }
  }
  # OpenBao's own login on the demo team's Postgres, which it uses to create
  # and drop short-lived users. External Secrets hands it to CloudNativePG,
  # which creates the role (base/tenants/demo/database-access.yaml).
  request "demo-db-openbao" {
    operation = "update"
    path      = "platform/data/demo-db-openbao"
    data = {
      data = {
        username = "openbao"
        password = { eval_source = "template", eval_type = "string", template = "{{ random 32 }}" }
      }
    }
  }
}

initialize "database" {
  # The demo team's Postgres (apps/demo-app/deploy/database.yaml). The
  # database may not exist yet when this runs, so the connection is not
  # checked now; OpenBao connects on the first request for credentials.
  request "demo-db" {
    operation = "update"
    path      = "database/config/demo-db"
    data = {
      plugin_name             = "postgresql-database-plugin"
      connection_url          = "postgresql://{{username}}:{{password}}@demo-db-rw.demo.svc:5432/app?sslmode=require"
      username                = "openbao"
      password = {
        eval_source     = "request"
        eval_type       = "string"
        initialize_name = "secrets"
        request_name    = "demo-db-openbao"
        field_selector  = ["map", "data", "password"]
      }
      password_authentication = "scram-sha-256"
      verify_connection       = false
      allowed_roles           = ["demo-app"]
    }
  }
  # A login for the app: a new Postgres user per request, valid for an hour
  # (renewable up to a day), that acts as the database owner "app" so the
  # tables it creates outlive it. Revoking the lease, or letting it expire,
  # ends its sessions and drops the user.
  request "demo-app-role" {
    operation = "update"
    path      = "database/roles/demo-app"
    data = {
      db_name               = "demo-db"
      default_ttl           = "1h"
      max_ttl               = "24h"
      creation_statements   = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/demo-app-create.sql" }
      revocation_statements = { eval_source = "file", eval_type = "string", path = "/openbao/selfinit/demo-app-revoke.sql" }
    }
  }
}
