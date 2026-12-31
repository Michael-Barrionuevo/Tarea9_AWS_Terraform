provider "aws" {
  region = "us-east-1"
}

# Security Group EC2
resource "aws_security_group" "mi-sg-ec2" {
  name        = "mi-security-group-terraform-ec2"
  description = "Security group para instancias EC2 de app-authors"
  vpc_id      = "vpc-099c069c84faa0e6d"
}

# Security Group ALB
resource "aws_security_group" "mi-sg-elb" {
  name        = "mi-security-group-terraform-elb"
  description = "Security group para ALB de app-authors"
  vpc_id      = "vpc-099c069c84faa0e6d"
}

# Security Group RDS (privado, solo desde EC2 en 5432)
resource "aws_security_group" "mi-sg-rds" {
  name        = "mi-security-group-terraform-rds"
  description = "Security group para RDS PostgreSQL Single-AZ"
  vpc_id      = "vpc-099c069c84faa0e6d"
}

# Reglas ALB
resource "aws_vpc_security_group_ingress_rule" "http_ingress_elb" {
  security_group_id = aws_security_group.mi-sg-elb.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "http_egress_elb" {
  security_group_id            = aws_security_group.mi-sg-elb.id
  referenced_security_group_id = aws_security_group.mi-sg-ec2.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

# Reglas EC2
resource "aws_vpc_security_group_ingress_rule" "http_ingress_ec2" {
  security_group_id            = aws_security_group.mi-sg-ec2.id
  referenced_security_group_id = aws_security_group.mi-sg-elb.id
  ip_protocol                  = "tcp"
  from_port                    = 8080
  to_port                      = 8080
}

resource "aws_vpc_security_group_egress_rule" "internet_egress_ec2" {
  security_group_id = aws_security_group.mi-sg-ec2.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# Reglas RDS (solo entrada 5432 desde SG EC2)
resource "aws_vpc_security_group_ingress_rule" "postgres_ingress_rds" {
  security_group_id            = aws_security_group.mi-sg-rds.id
  referenced_security_group_id = aws_security_group.mi-sg-ec2.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# Subnet group privado para RDS (ajusta a tus subredes privadas de la VPC)
resource "aws_db_subnet_group" "rds_subnets" {
  name = "rds-authors-subnet-group"
  subnet_ids = [
    "subnet-0552f322a39a2b5b6",
    "subnet-06baa292fce8e66ff",
    "subnet-0212f3ec4f07aaec4",
    "subnet-06b3d11fdaeacde5d",
    "subnet-0e6943576f833121c",
    "subnet-0c05f1a5a05104ca9"
  ]
}

# RDS PostgreSQL Single-AZ privada (sin clúster)
resource "aws_db_instance" "authors_db" {
  identifier             = "authors-postgres-single-az"
  engine                 = "postgres"
  instance_class         = "db.t3.micro"
  allocated_storage      = 20
  db_name                = "grupaldb"
  username               = "postgres"
  password               = "Badboy22"
  db_subnet_group_name   = aws_db_subnet_group.rds_subnets.name
  vpc_security_group_ids = [aws_security_group.mi-sg-rds.id]
  multi_az               = false
  publicly_accessible    = false
  skip_final_snapshot    = true
}

# 3 instancias EC2 corriendo app-authors
resource "aws_instance" "mi-instancia-ec2" {
  count                       = 3
  ami                         = "ami-03bb220679d2049ac"
  instance_type               = "t3.small" # t2.micro suele quedarse corta al compilar Gradle + Quarkus
  key_name                    = "llave-tarea9-mb"
  vpc_security_group_ids      = [aws_security_group.mi-sg-ec2.id]
  user_data_replace_on_change = true
  depends_on = [
    aws_vpc_security_group_egress_rule.internet_egress_ec2,
    aws_db_instance.authors_db
  ]

  user_data = <<-EOF
    #!/bin/bash
    set -e
    dnf update -y
    dnf install -y git java-21-amazon-corretto-devel

    git clone https://github.com/Michael-Barrionuevo/Tarea9_AWS.git /opt/app
    cd /opt/app
    chmod +x gradlew
    ./gradlew :app-authors:build -x test

    cat >/etc/systemd/system/app-authors.service <<SERVICE
    [Unit]
    Description=Quarkus app-authors
    After=network.target

    [Service]
    Environment=CONSUL_ENABLED=false
    Environment=QUARKUS_HTTP_PORT=8080
    Environment=DB_URL=jdbc:postgresql://${aws_db_instance.authors_db.address}:5432/${aws_db_instance.authors_db.db_name}
    Environment=DB_USER=${aws_db_instance.authors_db.username}
    Environment=DB_PASSWORD=${aws_db_instance.authors_db.password}
    ExecStart=/usr/bin/java -jar /opt/app/app-authors/build/quarkus-app/quarkus-run.jar
    Restart=always

    [Install]
    WantedBy=multi-user.target
    SERVICE

    systemctl daemon-reload
    systemctl enable --now app-authors
  EOF

  tags = {
    Name = "mi-instancia-ec2-${count.index + 1}"
  }
}

# ALB
resource "aws_lb" "mi-alb" {
  name               = "mi-alb-terraform"
  internal           = false
  load_balancer_type = "application"
  ip_address_type    = "ipv4"
  security_groups    = [aws_security_group.mi-sg-elb.id]
  subnets = [
    "subnet-0552f322a39a2b5b6",
    "subnet-06baa292fce8e66ff",
    "subnet-0212f3ec4f07aaec4",
    "subnet-06b3d11fdaeacde5d",
    "subnet-0e6943576f833121c",
    "subnet-0c05f1a5a05104ca9"
  ]

  tags = {
    Name = "mi-alb-terraform"
  }
}

# Target Group apuntando a /q/health/ready en 8080
resource "aws_lb_target_group" "mi-target-group" {
  name                          = "mi-target-group-terraform"
  port                          = 8080
  protocol                      = "HTTP"
  protocol_version              = "HTTP1"
  target_type                   = "instance"
  vpc_id                        = "vpc-099c069c84faa0e6d"
  load_balancing_algorithm_type = "round_robin"

  health_check {
    enabled             = true
    protocol            = "HTTP"
    port                = 8080
    path                = "/q/health/ready"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
    matcher             = "200"
  }

  tags = {
    Name = "mi-target-group-terraform"
  }
}

resource "aws_lb_target_group_attachment" "mi-target-group-attachment" {
  count            = 3
  target_group_arn = aws_lb_target_group.mi-target-group.arn
  target_id        = aws_instance.mi-instancia-ec2[count.index].id
  port             = 8080
}

resource "aws_lb_listener" "mi-listener" {
  load_balancer_arn = aws_lb.mi-alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.mi-target-group.arn
  }
}