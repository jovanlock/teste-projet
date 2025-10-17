# main.tf - Blog App MERN Stack sur Kubernetes avec Terraform
# Infrastructure as Code Standard Industrie

terraform {
  required_version = ">= 1.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.23"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.11"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }

  # Backend pour stocker l'état (optionnel mais recommandé)
  backend "local" {
    path = "terraform.tfstate"
  }
}

# ====================================
# PROVIDER CONFIGURATION
# ====================================

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = var.kube_context
}

provider "helm" {
  kubernetes {
    config_path    = "~/.kube/config"
    config_context = var.kube_context
  }
}

# ====================================
# VARIABLES
# ====================================

variable "project_name" {
  description = "Nom du projet"
  type        = string
  default     = "blog-app"
}

variable "environment" {
  description = "Environnement de déploiement"
  type        = string
  default     = "dev"
  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "Environment doit être dev, staging ou prod."
  }
}

variable "kube_context" {
  description = "Contexte Kubernetes à utiliser"
  type        = string
  default     = "minikube"
}

variable "replica_count" {
  description = "Nombre de réplicas pour chaque service"
  type = object({
    frontend = number
    backend  = number
  })
  default = {
    frontend = 2
    backend  = 3
  }
}

variable "frontend_image" {
  description = "Image Docker du frontend"
  type        = string
  default     = "blog-app-frontend:latest"
}

variable "backend_image" {
  description = "Image Docker du backend"
  type        = string
  default     = "blog-app-backend:latest"
}

variable "enable_ingress" {
  description = "Activer Ingress pour l'accès externe"
  type        = bool
  default     = true
}

variable "domain_name" {
  description = "Nom de domaine pour l'application"
  type        = string
  default     = "blog-app.local"
}

# ====================================
# LOCALS
# ====================================

locals {
  namespace = "${var.project_name}-${var.environment}"
  
  common_labels = {
    app         = var.project_name
    environment = var.environment
    managed_by  = "terraform"
  }
  
  backend_labels = merge(local.common_labels, {
    component = "backend"
    tier      = "api"
  })
  
  frontend_labels = merge(local.common_labels, {
    component = "frontend"
    tier      = "web"
  })
  
  mongo_labels = merge(local.common_labels, {
    component = "database"
    tier      = "data"
  })
}

# ====================================
# SECRETS MANAGEMENT
# ====================================

resource "random_password" "jwt_secret" {
  length  = 64
  special = false
}

resource "random_password" "mongo_root_password" {
  length  = 32
  special = true
}

resource "random_password" "mongo_app_password" {
  length  = 32
  special = true
}

# ====================================
# NAMESPACE
# ====================================

resource "kubernetes_namespace" "blog_app" {
  metadata {
    name = local.namespace
    
    labels = local.common_labels
    
    annotations = {
      description = "Namespace pour l'application Blog App"
      contact     = "devops@example.com"
    }
  }
}

# ====================================
# SECRETS
# ====================================

resource "kubernetes_secret" "app_secrets" {
  metadata {
    name      = "${var.project_name}-secrets"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.common_labels
  }

  data = {
    jwt-secret           = random_password.jwt_secret.result
    mongo-root-password  = random_password.mongo_root_password.result
    mongo-app-password   = random_password.mongo_app_password.result
    mongo-app-username   = "blogapp"
  }

  type = "Opaque"
}

# ====================================
# CONFIGMAPS
# ====================================

resource "kubernetes_config_map" "app_config" {
  metadata {
    name      = "${var.project_name}-config"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.common_labels
  }

  data = {
    environment          = var.environment
    mongo-database       = "BlogApp"
    backend-port        = "5001"
    frontend-port       = "80"
    log-level           = var.environment == "prod" ? "error" : "debug"
  }
}

# Script d'initialisation MongoDB
resource "kubernetes_config_map" "mongo_init" {
  metadata {
    name      = "${var.project_name}-mongo-init"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.mongo_labels
  }

  data = {
    "init-mongo.js" = <<-EOF
      db = db.getSiblingDB('BlogApp');
      
      db.createUser({
        user: 'blogapp',
        pwd: '${random_password.mongo_app_password.result}',
        roles: [
          {
            role: 'readWrite',
            db: 'BlogApp'
          }
        ]
      });
      
      db.createCollection('posts');
      db.createCollection('users');
      
      print('Database initialized successfully!');
    EOF
  }
}

# ====================================
# PERSISTENT VOLUMES
# ====================================

resource "kubernetes_persistent_volume_claim" "mongo_data" {
  metadata {
    name      = "${var.project_name}-mongo-pvc"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.mongo_labels
  }

  spec {
    access_modes = ["ReadWriteOnce"]
    
    resources {
      requests = {
        storage = "10Gi"
      }
    }
    
    storage_class_name = "standard"
  }

  wait_until_bound = false
}

# ====================================
# MONGODB DEPLOYMENT
# ====================================

resource "kubernetes_deployment" "mongo" {
  metadata {
    name      = "${var.project_name}-mongo"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.mongo_labels
  }

  spec {
    replicas = 1  # StatefulSet serait mieux pour prod
    
    selector {
      match_labels = {
        app       = var.project_name
        component = "database"
      }
    }

    template {
      metadata {
        labels = local.mongo_labels
      }

      spec {
        container {
          name  = "mongodb"
          image = "mongo:7.0"
          
          port {
            container_port = 27017
            name          = "mongo"
          }

          env {
            name = "MONGO_INITDB_ROOT_USERNAME"
            value = "admin"
          }

          env {
            name = "MONGO_INITDB_ROOT_PASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret.app_secrets.metadata[0].name
                key  = "mongo-root-password"
              }
            }
          }

          env {
            name = "MONGO_INITDB_DATABASE"
            value_from {
              config_map_key_ref {
                name = kubernetes_config_map.app_config.metadata[0].name
                key  = "mongo-database"
              }
            }
          }

          volume_mount {
            name       = "mongo-data"
            mount_path = "/data/db"
          }

          volume_mount {
            name       = "mongo-init"
            mount_path = "/docker-entrypoint-initdb.d"
            read_only  = true
          }

          resources {
            limits = {
              cpu    = var.environment == "prod" ? "2000m" : "1000m"
              memory = var.environment == "prod" ? "2Gi" : "1Gi"
            }
            requests = {
              cpu    = var.environment == "prod" ? "500m" : "250m"
              memory = var.environment == "prod" ? "1Gi" : "512Mi"
            }
          }

          liveness_probe {
            exec {
              command = ["mongosh", "--eval", "db.adminCommand('ping')"]
            }
            initial_delay_seconds = 30
            period_seconds        = 10
            timeout_seconds       = 5
            failure_threshold     = 3
          }

          readiness_probe {
            exec {
              command = ["mongosh", "--eval", "db.adminCommand('ping')"]
            }
            initial_delay_seconds = 10
            period_seconds        = 5
            timeout_seconds       = 3
            failure_threshold     = 3
          }
        }

        volume {
          name = "mongo-data"
          persistent_volume_claim {
            claim_name = kubernetes_persistent_volume_claim.mongo_data.metadata[0].name
          }
        }

        volume {
          name = "mongo-init"
          config_map {
            name = kubernetes_config_map.mongo_init.metadata[0].name
          }
        }
      }
    }
  }
}

# ====================================
# MONGODB SERVICE
# ====================================

resource "kubernetes_service" "mongo" {
  metadata {
    name      = "${var.project_name}-mongo-service"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.mongo_labels
  }

  spec {
    selector = {
      app       = var.project_name
      component = "database"
    }

    port {
      name        = "mongo"
      port        = 27017
      target_port = 27017
      protocol    = "TCP"
    }

    type = "ClusterIP"  # Interne seulement
  }
}

# ====================================
# BACKEND DEPLOYMENT
# ====================================

resource "kubernetes_deployment" "backend" {
  metadata {
    name      = "${var.project_name}-backend"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.backend_labels
  }

  spec {
    replicas = var.replica_count.backend

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_surge       = 1
        max_unavailable = 0
      }
    }

    selector {
      match_labels = {
        app       = var.project_name
        component = "backend"
      }
    }

    template {
      metadata {
        labels = local.backend_labels
        annotations = {
          prometheus_io_scrape = "true"
          prometheus_io_port   = "5001"
        }
      }

      spec {
        # Attendre que MongoDB soit prêt
        init_container {
          name  = "wait-for-mongo"
          image = "busybox:latest"
          command = [
            "sh", "-c",
            "until nc -z ${kubernetes_service.mongo.metadata[0].name} 27017; do echo waiting for mongo; sleep 2; done"
          ]
        }

        container {
          name              = "backend"
          image             = var.backend_image
          image_pull_policy = var.environment == "prod" ? "Always" : "IfNotPresent"

          port {
            container_port = 5001
            name          = "http"
            protocol      = "TCP"
          }

          env {
            name  = "NODE_ENV"
            value = var.environment == "prod" ? "production" : "development"
          }

          env {
            name  = "PORT"
            value = "5001"
          }

          env {
            name  = "MONGO_URI"
            value = "mongodb://$(MONGO_USER):$(MONGO_PASSWORD)@${kubernetes_service.mongo.metadata[0].name}:27017/BlogApp?authSource=admin"
          }

          env {
            name = "MONGO_USER"
            value_from {
              secret_key_ref {
                name = kubernetes_secret.app_secrets.metadata[0].name
                key  = "mongo-app-username"
              }
            }
          }

          env {
            name = "MONGO_PASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret.app_secrets.metadata[0].name
                key  = "mongo-app-password"
              }
            }
          }

          env {
            name = "JWT_SECRET"
            value_from {
              secret_key_ref {
                name = kubernetes_secret.app_secrets.metadata[0].name
                key  = "jwt-secret"
              }
            }
          }

          resources {
            limits = {
              cpu    = var.environment == "prod" ? "1000m" : "500m"
              memory = var.environment == "prod" ? "1Gi" : "512Mi"
            }
            requests = {
              cpu    = var.environment == "prod" ? "250m" : "100m"
              memory = var.environment == "prod" ? "512Mi" : "256Mi"
            }
          }

          liveness_probe {
            http_get {
              path = "/health"
              port = 5001
            }
            initial_delay_seconds = 30
            period_seconds        = 10
            timeout_seconds       = 5
            failure_threshold     = 3
          }

          readiness_probe {
            http_get {
              path = "/health"
              port = 5001
            }
            initial_delay_seconds = 10
            period_seconds        = 5
            timeout_seconds       = 3
            failure_threshold     = 3
          }

          security_context {
            run_as_non_root = true
            run_as_user     = 1000
            read_only_root_filesystem = false
            allow_privilege_escalation = false
            
            capabilities {
              drop = ["ALL"]
            }
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_deployment.mongo,
    kubernetes_service.mongo
  ]
}

# ====================================
# BACKEND SERVICE
# ====================================

resource "kubernetes_service" "backend" {
  metadata {
    name      = "${var.project_name}-backend-service"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.backend_labels
  }

  spec {
    selector = {
      app       = var.project_name
      component = "backend"
    }

    port {
      name        = "http"
      port        = 80
      target_port = 5001
      protocol    = "TCP"
    }

    type = "ClusterIP"
  }
}

# ====================================
# FRONTEND DEPLOYMENT
# ====================================

resource "kubernetes_deployment" "frontend" {
  metadata {
    name      = "${var.project_name}-frontend"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.frontend_labels
  }

  spec {
    replicas = var.replica_count.frontend

    strategy {
      type = "RollingUpdate"
      rolling_update {
        max_surge       = 1
        max_unavailable = 0
      }
    }

    selector {
      match_labels = {
        app       = var.project_name
        component = "frontend"
      }
    }

    template {
      metadata {
        labels = local.frontend_labels
      }

      spec {
        container {
          name              = "frontend"
          image             = var.frontend_image
          image_pull_policy = var.environment == "prod" ? "Always" : "IfNotPresent"

          port {
            container_port = 80
            name          = "http"
            protocol      = "TCP"
          }

          env {
            name  = "REACT_APP_API_URL"
            value = "http://${kubernetes_service.backend.metadata[0].name}"
          }

          resources {
            limits = {
              cpu    = "500m"
              memory = "512Mi"
            }
            requests = {
              cpu    = "100m"
              memory = "128Mi"
            }
          }

          liveness_probe {
            http_get {
              path = "/"
              port = 80
            }
            initial_delay_seconds = 15
            period_seconds        = 10
            timeout_seconds       = 3
            failure_threshold     = 3
          }

          readiness_probe {
            http_get {
              path = "/"
              port = 80
            }
            initial_delay_seconds = 5
            period_seconds        = 5
            timeout_seconds       = 3
            failure_threshold     = 3
          }

          security_context {
            run_as_non_root = true
            run_as_user     = 101  # nginx user
            read_only_root_filesystem = false
            allow_privilege_escalation = false
            
            capabilities {
              drop = ["ALL"]
              add  = ["NET_BIND_SERVICE"]
            }
          }
        }
      }
    }
  }

  depends_on = [
    kubernetes_deployment.backend,
    kubernetes_service.backend
  ]
}

# ====================================
# FRONTEND SERVICE
# ====================================

resource "kubernetes_service" "frontend" {
  metadata {
    name      = "${var.project_name}-frontend-service"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.frontend_labels
  }

  spec {
    selector = {
      app       = var.project_name
      component = "frontend"
    }

    port {
      name        = "http"
      port        = 80
      target_port = 80
      protocol    = "TCP"
    }

    type = var.enable_ingress ? "ClusterIP" : "LoadBalancer"
  }
}

# ====================================
# INGRESS (Optional)
# ====================================

resource "kubernetes_ingress_v1" "app_ingress" {
  count = var.enable_ingress ? 1 : 0

  metadata {
    name      = "${var.project_name}-ingress"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.common_labels
    
    annotations = {
      "nginx.ingress.kubernetes.io/rewrite-target" = "/"
      "cert-manager.io/cluster-issuer"            = "letsencrypt-prod"
    }
  }

  spec {
    ingress_class_name = "nginx"

    rule {
      host = var.domain_name

      http {
        path {
          path      = "/"
          path_type = "Prefix"

          backend {
            service {
              name = kubernetes_service.frontend.metadata[0].name
              port {
                number = 80
              }
            }
          }
        }

        path {
          path      = "/api"
          path_type = "Prefix"

          backend {
            service {
              name = kubernetes_service.backend.metadata[0].name
              port {
                number = 80
              }
            }
          }
        }
      }
    }
  }
}

# ====================================
# HORIZONTAL POD AUTOSCALER
# ====================================

resource "kubernetes_horizontal_pod_autoscaler_v2" "backend_hpa" {
  count = var.environment == "prod" ? 1 : 0

  metadata {
    name      = "${var.project_name}-backend-hpa"
    namespace = kubernetes_namespace.blog_app.metadata[0].name
    labels    = local.backend_labels
  }

  spec {
    scale_target_ref {
      api_version = "apps/v1"
      kind        = "Deployment"
      name        = kubernetes_deployment.backend.metadata[0].name
    }

    min_replicas = 3
    max_replicas = 10

    metric {
      type = "Resource"
      resource {
        name = "cpu"
        target {
          type                = "Utilization"
          average_utilization = 70
        }
      }
    }

    metric {
      type = "Resource"
      resource {
        name = "memory"
        target {
          type                = "Utilization"
          average_utilization = 80
        }
      }
    }
  }
}

# ====================================
# OUTPUTS
# ====================================

output "namespace" {
  description = "Namespace Kubernetes"
  value       = kubernetes_namespace.blog_app.metadata[0].name
}

output "frontend_service" {
  description = "Service frontend"
  value = {
    name = kubernetes_service.frontend.metadata[0].name
    type = kubernetes_service.frontend.spec[0].type
  }
}

output "backend_service" {
  description = "Service backend"
  value = {
    name = kubernetes_service.backend.metadata[0].name
    type = kubernetes_service.backend.spec[0].type
  }
}

output "mongo_service" {
  description = "Service MongoDB"
  value = {
    name = kubernetes_service.mongo.metadata[0].name
    type = kubernetes_service.mongo.spec[0].type
  }
}

output "ingress_url" {
  description = "URL d'accès via Ingress"
  value       = var.enable_ingress ? "http://${var.domain_name}" : "Ingress désactivé"
}

output "deployment_summary" {
  description = "Résumé du déploiement"
  value = <<-EOT

  ═══════════════════════════════════════════════════════════════
  ✨ Infrastructure Kubernetes Blog App déployée avec succès !
  ═══════════════════════════════════════════════════════════════

  📦 Namespace: ${kubernetes_namespace.blog_app.metadata[0].name}
  🌍 Environment: ${var.environment}

  🚀 Services déployés:
     Frontend:  ${kubernetes_service.frontend.metadata[0].name} (${var.replica_count.frontend} replicas)
     Backend:   ${kubernetes_service.backend.metadata[0].name} (${var.replica_count.backend} replicas)
     MongoDB:   ${kubernetes_service.mongo.metadata[0].name}

  🌐 Accès:
     ${var.enable_ingress ? "Ingress: http://${var.domain_name}" : "LoadBalancer: voir 'kubectl get svc -n ${kubernetes_namespace.blog_app.metadata[0].name}'"}

  🔧 Commandes utiles:
     # Voir les pods
     kubectl get pods -n ${kubernetes_namespace.blog_app.metadata[0].name}

     # Logs backend
     kubectl logs -f -l component=backend -n ${kubernetes_namespace.blog_app.metadata[0].name}

     # Logs frontend
     kubectl logs -f -l component=frontend -n ${kubernetes_namespace.blog_app.metadata[0].name}

     # Port-forward pour test local
     kubectl port-forward svc/${kubernetes_service.frontend.metadata[0].name} 3000:80 -n ${kubernetes_namespace.blog_app.metadata[0].name}

     # Scaling manuel
     kubectl scale deployment ${kubernetes_deployment.backend.metadata[0].name} --replicas=5 -n ${kubernetes_namespace.blog_app.metadata[0].name}

     # Describe resources
     kubectl describe deployment ${kubernetes_deployment.backend.metadata[0].name} -n ${kubernetes_namespace.blog_app.metadata[0].name}

  ═══════════════════════════════════════════════════════════════

  EOT
}

output "kubectl_commands" {
  description = "Commandes kubectl essentielles"
  value = {
    view_pods     = "kubectl get pods -n ${kubernetes_namespace.blog_app.metadata[0].name}"
    view_services = "kubectl get svc -n ${kubernetes_namespace.blog_app.metadata[0].name}"
    view_ingress  = var.enable_ingress ? "kubectl get ingress -n ${kubernetes_namespace.blog_app.metadata[0].name}" : "N/A"
    backend_logs  = "kubectl logs -f -l component=backend -n ${kubernetes_namespace.blog_app.metadata[0].name}"
    frontend_logs = "kubectl logs -f -l component=frontend -n ${kubernetes_namespace.blog_app.metadata[0].name}"
    port_forward  = "kubectl port-forward svc/${kubernetes_service.frontend.metadata[0].name} 3000:80 -n ${kubernetes_namespace.blog_app.metadata[0].name}"
  }
}
