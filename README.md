# oracle-vps-free

GitHub Action que tenta criar uma VM Always Free (Ampere A1: 2 OCPUs, 12 GB de RAM, 100 GB de disco, Ubuntu 24.04) na Oracle Cloud a cada 5 minutos, até a região ter capacidade. Quando a VM é criada, o próprio workflow desliga o agendamento.

Todas as credenciais ficam em GitHub Secrets: `OCI_USER`, `OCI_TENANCY`, `OCI_FINGERPRINT`, `OCI_REGION`, `OCI_KEY`, `OCI_SUBNET`, `SSH_PUBLIC_KEY`.

Para rodar na hora: aba **Actions → Criar VPS Oracle Always Free → Run workflow**.
