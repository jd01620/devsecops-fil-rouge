# Identifiants : aucun dans le code. Le provider les lit dans l'environnement
# (profil AWS local, ou OIDC dans le pipeline).
provider "aws" {
  region = "us-east-1"
}

data "aws_caller_identity" "current" {}

# Clé KMS du projet : chiffre le disque, le bucket et le secret.
resource "aws_kms_key" "cantine" {
  description         = "Cle de chiffrement du projet Cantine"
  enable_key_rotation = true
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AdministrationParLeCompte"
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
      Action    = "kms:*"
      Resource  = "*"
    }]
  })
}

# Plus de SSH : l'administration passe par SSM Session Manager.
# Le port 5000 n'est ouvert qu'au réseau interne (load balancer), plus à Internet.
resource "aws_security_group" "web" {
  name        = "cantine-web"
  description = "API Cantine : entree depuis le reseau interne uniquement"

  ingress {
    description = "API depuis le load balancer interne"
    from_port   = 5000
    to_port     = 5000
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/16"]
  }

  egress {
    description = "HTTPS sortant : SSM, Secrets Manager, S3, registre d'images"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_iam_role" "web" {
  name = "cantine-web"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Moindre privilège : lire et écrire dans son bucket, lire son secret, rien d'autre.
resource "aws_iam_role_policy" "web" {
  name = "cantine-web"
  role = aws_iam_role.web.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListerSonBucket"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.menus.arn
      },
      {
        Sid      = "LireEcrireSesMenus"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${aws_s3_bucket.menus.arn}/*"
      },
      {
        Sid      = "LireSonSecret"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_secretsmanager_secret.payment.arn
      },
      {
        Sid      = "DechiffrerAvecLaCleDuProjet"
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = aws_kms_key.cantine.arn
      }
    ]
  })
}

# Session Manager remplace SSH.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.web.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "web" {
  name = "cantine-web"
  role = aws_iam_role.web.name
}

# Le secret de paiement est rangé dans Secrets Manager. Sa valeur n'est pas
# dans le code : elle est saisie à part (console ou CLI).
resource "aws_secretsmanager_secret" "payment" {
  #checkov:skip=CKV2_AWS_57:Cle fournie par le prestataire de paiement, rotation manuelle. Revue le 2027-06-30.
  name       = "cantine/payment-api-key"
  kms_key_id = aws_kms_key.cantine.arn
}

resource "aws_instance" "web" {
  #checkov:skip=CKV_AWS_126:Projet ecole, une seule instance, pas de supervision detaillee. Revue le 2027-06-30.
  ami                    = "ami-0123456789abcdef0"
  instance_type          = "t3.micro"
  vpc_security_group_ids = [aws_security_group.web.id]
  iam_instance_profile   = aws_iam_instance_profile.web.name
  ebs_optimized          = true

  # IMDSv2 obligatoire : plus de vol des identifiants par une simple requête GET.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted  = true
    kms_key_id = aws_kms_key.cantine.arn
  }

  # Plus aucun secret ici : il est lu au démarrage dans Secrets Manager.
  # Image référencée par son empreinte (celle signée au TP 5).
  user_data = <<-EOF
    #!/bin/bash
    PAYMENT_API_KEY=$(aws secretsmanager get-secret-value --secret-id cantine/payment-api-key --query SecretString --output text)
    docker run -d -p 5000:5000 -e PAYMENT_API_KEY="$PAYMENT_API_KEY" ghcr.io/jd01620/cantine@sha256:0000000000000000000000000000000000000000000000000000000000000000
  EOF
}

# Bucket privé, chiffré, versionné.
resource "aws_s3_bucket" "menus" {
  #checkov:skip=CKV_AWS_18:Projet ecole, pas de journalisation des acces. Revue le 2027-06-30.
  #checkov:skip=CKV_AWS_144:Projet ecole, pas de replication inter-regions. Revue le 2027-06-30.
  #checkov:skip=CKV2_AWS_62:Projet ecole, aucune notification d'evenement utile. Revue le 2027-06-30.
  #checkov:skip=CKV2_AWS_61:Projet ecole, menus conserves sans cycle de vie. Revue le 2027-06-30.
  bucket = "cantine-menus-esgi"
}

resource "aws_s3_bucket_public_access_block" "menus" {
  bucket                  = aws_s3_bucket.menus.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "menus" {
  bucket = aws_s3_bucket.menus.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.cantine.arn
    }
  }
}

resource "aws_s3_bucket_versioning" "menus" {
  bucket = aws_s3_bucket.menus.id
  versioning_configuration {
    status = "Enabled"
  }
}
