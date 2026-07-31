# Deployment Guide - LXC Container on Proxmox

This guide explains how to deploy the Zaptec Usage Report service as an automated monthly report generator in an LXC container on Proxmox.

## Overview

The service will:
- Run automatically on the last day of each month at 8:00 AM
- Generate a detailed Excel report for the current month (1st through the last day)
- Send the report via email to configured recipients
- Use systemd timers for reliable scheduling

Optionally, a persistent **Web UI** (`--web` mode) can be enabled alongside the timer service to browse, filter, and export sessions on demand via a browser at `http://<container-ip>:5080`.

## Prerequisites

### Proxmox LXC Container Requirements
- **OS**: Debian 12 (Bookworm) or Ubuntu 22.04/24.04 LTS
- **RAM**: Minimum 512MB, recommended 1GB
- **Disk**: 2GB minimum
- **Network**: Internet access (for API calls and SMTP)
- **Firewall**: Allow outbound SMTP (port 465 recommended for attachments)

### Required Information
- Zaptec API credentials (username/password)
- Zaptec Installation ID
- SMTP server details (server, port, credentials)
- Email recipients

## Installation Steps

### 1. Create LXC Container in Proxmox

```bash
# In Proxmox web UI:
# 1. Create CT -> Select Debian 12 template
# 2. Configure: 1GB RAM, 4GB disk, 1 CPU core
# 3. Network: DHCP or static IP
# 4. Start the container
```

### 2. Access the Container

```bash
# From Proxmox host
pct enter <container-id>

# Or via SSH
ssh root@<container-ip>
```

### 3. Upload the Project

Transfer the project files to the container. You have several options:

**Option A: Pre-build locally (Recommended - Faster)**
```bash
# On your local machine, build the application first
cd /path/to/ZaptecUsageReport
./build-for-deployment.sh

# This creates a 'publish' folder with compiled binaries
# Now transfer the entire project to the container
scp -r . root@<container-ip>:/tmp/ZaptecUsageReport
```

**Option B: Using git**
```bash
# Install git in the container
apt-get update && apt-get install -y git

# Clone the repository
cd /tmp
git clone <your-repo-url>
cd ZaptecUsageReport
```

**Option C: Using SCP without pre-building**
```bash
# From your local machine
scp -r /path/to/ZaptecUsageReport root@<container-ip>:/tmp/
# The deployment script will install SDK and build in the container
```

**Option D: Using Proxmox web UI**
Upload files through the Proxmox web interface

### 4. Run the Deployment Script

```bash
cd /tmp/ZaptecUsageReport
chmod +x deploy.sh
./deploy.sh
```

The script will:
- Install .NET 10.0 ASP.NET Core Runtime (`aspnetcore-runtime-10.0`)
- Create application user and directories
- Build and publish the application
- Install systemd service and timer (mode `600` — they hold credentials)
- Configure permissions

The script is safe to re-run against an existing installation: it preserves
`appsettings.json`, `template.xlsx` and the credentials in the systemd unit. See
[Update the Application](#update-the-application) for details.

> **Note:** The project now uses `Microsoft.NET.Sdk.Web`, which requires `aspnetcore-runtime-10.0` on the server instead of the base `dotnet-runtime-10.0`. The ASP.NET Core runtime is a superset and includes everything needed.

### 5. Configure the Application

#### 5.1 Edit appsettings.json

```bash
nano /opt/zaptec-report/appsettings.json
```

Update the configuration:

```json
{
  "Zaptec": {
    "ApiBaseUrl": "https://api.zaptec.com",
    "InstallationId": "your-installation-id-here"
  },
  "Email": {
    "SmtpServer": "posteo.de",
    "SmtpPort": 465,
    "UseSsl": true,
    "FromEmail": "your-email@posteo.de",
    "FromName": "Zaptec Report Service",
    "ToEmails": [
      "recipient1@example.com",
      "recipient2@example.com"
    ],
    "CcEmails": [],
    "BccEmails": [],
    "SubjectTemplate": "Zaptec Usage Report - {0:MMMM yyyy}"
  }
}
```

#### 5.2 Configure Credentials

Edit the systemd service file to add credentials:

```bash
nano /etc/systemd/system/zaptec-report.service
```

Uncomment and update these lines:

```ini
Environment="Zaptec__Username=your_email@example.com"
Environment="Zaptec__Password=your_zaptec_password"
Environment="Email__Username=your-email@posteo.de"
Environment="Email__Password=your_posteo_app_password"
```

**Note for Posteo users:**
- Create an App Password for SMTP access
- Visit https://posteo.de/en/help/app-passwords for instructions
- Use your Posteo email address as `Email__Username`
- Use the generated app password as `Email__Password`

#### 5.3 Add the Template File

Upload your `template.xlsx` file to the container:

```bash
# From your local machine
scp template.xlsx root@<container-ip>:/opt/zaptec-report/

# Or create it directly in the container
# See TEMPLATE_INSTRUCTIONS.md for details
```

Set proper permissions:
```bash
chown zaptec:zaptec /opt/zaptec-report/template.xlsx
chmod 644 /opt/zaptec-report/template.xlsx
```

### 6. Reload and Test

```bash
# Reload systemd to pick up configuration changes
systemctl daemon-reload

# Test the service manually
systemctl start zaptec-report.service

# Check the logs
journalctl -u zaptec-report.service -f
```

If successful, you should see:
```
[Service Mode] Generating report for YYYY-MM-DD to YYYY-MM-DD
[Service Mode] Excel report created: /tmp/ZaptecReport_...
[Service Mode] Sending email to recipient@example.com...
[Service Mode] Email sent successfully!
```

### 7. Enable Automatic Scheduling

```bash
# Enable the timer (if not already enabled)
systemctl enable zaptec-report.timer
systemctl start zaptec-report.timer

# Check timer status
systemctl status zaptec-report.timer

# List next scheduled run
systemctl list-timers zaptec-report.timer
```

## Management Commands

### Check Service Status
```bash
systemctl status zaptec-report.service
```

### View Logs
```bash
# Real-time logs
journalctl -u zaptec-report.service -f

# Last 100 lines
journalctl -u zaptec-report.service -n 100

# Logs from today
journalctl -u zaptec-report.service --since today

# Logs from specific date
journalctl -u zaptec-report.service --since "2025-01-01"
```

### Manual Execution
```bash
# Trigger the report manually (useful for testing)
systemctl start zaptec-report.service
```

### Timer Management
```bash
# Check when the timer will run next
systemctl list-timers zaptec-report.timer

# Restart timer
systemctl restart zaptec-report.timer

# Disable automatic runs
systemctl stop zaptec-report.timer
systemctl disable zaptec-report.timer
```

### Update the Application

**Build locally, then re-run `deploy.sh` in the container.** The container only
needs the ASP.NET Core *runtime*; it typically has no .NET 10 SDK (an SDK 9.x is
not enough — the project targets `net10.0`), so the publish step has to happen on
your workstation.

```bash
# 1. On your workstation: pull and build
cd /path/to/ZaptecUsageReport
git pull
./build-for-deployment.sh

# 2. Copy the project (including the fresh 'publish' folder) to the container
scp -r . root@<container-ip>:/tmp/ZaptecUsageReport

# 3. In the container: re-run the deployment script
ssh root@<container-ip>
cd /tmp/ZaptecUsageReport
./deploy.sh
```

`deploy.sh` detects the existing installation and runs in update mode:

- It stops `zaptec-report.timer` and `zaptec-report.service` before replacing
  files, and starts the timer again at the end.
- If `zaptec-report-web.service` is running it is stopped too, and restarted
  afterwards. The web UI runs the same executable out of `/opt/zaptec-report`,
  and Linux refuses to overwrite a running binary (`ETXTBSY`, "Text file busy"),
  so the deployment would otherwise abort partway through.
- `/opt/zaptec-report/appsettings.json` and `/opt/zaptec-report/template.xlsx`
  are **preserved**. The publish output contains a sample `appsettings.json` and
  a sample `template.xlsx` (the latter is `CopyToOutputDirectory=Always`, so it
  is always in the output) — the script stashes the real files, lets the publish
  land, and puts the real ones back. They are only installed from the repo when
  the server does not have them yet.
- `/etc/systemd/system/zaptec-report.service` is **not** blindly overwritten. The
  existing unit is backed up, its active `Environment=` lines (your Zaptec and
  Posteo credentials) are read out, and the new unit is written with those lines
  re-injected under `[Service]`. If the merge cannot be done safely, the existing
  unit is left untouched and the script says so.
- Timestamped copies of everything it touched are written to
  `/var/backups/zaptec-report/<date>-<time>/` (mode 700, root only).

Verify afterwards:

```bash
systemctl show zaptec-report.service | grep Environment
systemctl list-timers zaptec-report.timer
```

> **Warning:** Do **not** run `dotnet publish -o /opt/zaptec-report` directly
> against the live installation. It overwrites `appsettings.json` (real
> InstallationId, recipients, `Pricing:CostPerKwh`, `ReportInfo`) and
> `template.xlsx` with the repo's samples. Likewise, do not `cp` a unit file from
> `systemd/` over an installed one — that destroys the credentials stored in it.
> Let `deploy.sh` handle both.

#### Updating only the binaries by hand

If you must do it manually, back up first and restore afterwards:

```bash
systemctl stop zaptec-report.timer
cp /opt/zaptec-report/appsettings.json /opt/zaptec-report/template.xlsx /root/
# ... copy the new publish output in ...
cp /root/appsettings.json /root/template.xlsx /opt/zaptec-report/
chown zaptec:zaptec /opt/zaptec-report/appsettings.json /opt/zaptec-report/template.xlsx
systemctl start zaptec-report.timer
```

## Troubleshooting

### Email Not Sending

**Check SMTP credentials:**
```bash
# Test SMTP connection manually (port 465 for SSL)
openssl s_client -connect posteo.de:465 -crlf
```

**Common issues:**
- Wrong SMTP server or port
- App password not configured (Posteo)
- Firewall blocking outbound SMTP
- Make sure you're using an app password from https://posteo.de/en/help/app-passwords

**Check logs:**
```bash
journalctl -u zaptec-report.service -n 50 --no-pager
```

### Authentication Failed

**Verify credentials:**
```bash
# Check environment variables in service
systemctl show zaptec-report.service | grep Environment
```

**Test credentials manually:**
```bash
cd /opt/zaptec-report
sudo -u zaptec ./ZaptecUsageReport --service
```

### Template File Not Found

```bash
# Verify file exists
ls -la /opt/zaptec-report/template.xlsx

# Check permissions
# Should be readable by 'zaptec' user
chown zaptec:zaptec /opt/zaptec-report/template.xlsx
chmod 644 /opt/zaptec-report/template.xlsx
```

### No Data / Empty Report

- Check date range (service generates report for the current month)
- Verify Installation ID is correct
- Check Zaptec API credentials
- Ensure there were charge sessions in the current month

### Timer Not Running

```bash
# Check if timer is enabled
systemctl is-enabled zaptec-report.timer

# Check timer status
systemctl status zaptec-report.timer

# Enable if needed
systemctl enable zaptec-report.timer
systemctl start zaptec-report.timer
```

## Security Considerations

### File Permissions
- Application directory: `750` (owner: zaptec:zaptec)
- Configuration files: `640` (owner: zaptec:zaptec)
- Template file: `644` (owner: zaptec:zaptec)

### Credentials
- Use environment variables in systemd (preferred)
- Never commit credentials to git
- Use app passwords for Gmail/Office365
- The systemd units hold secrets, so they must stay at `600`. `deploy.sh`
  installs them that way; if you ever replace one by hand, re-apply it:
  `chmod 600 /etc/systemd/system/zaptec-report.service`
- Backups under `/var/backups/zaptec-report/` contain those credentials too —
  the directory is `700`, keep it that way

### Network
- Firewall: Allow only outbound HTTPS (443) and SMTP (587/465)
- No inbound ports needed
- Consider using VPN or private SMTP relay

## Customization

### Change Schedule

Edit `/etc/systemd/system/zaptec-report.timer`:

```ini
# Run on 2nd of month at 10:00 AM
OnCalendar=*-*-02 10:00:00

# Run weekly on Monday at 9:00 AM
OnCalendar=Mon *-*-* 09:00:00

# Run daily at midnight
OnCalendar=daily
```

After editing:
```bash
systemctl daemon-reload
systemctl restart zaptec-report.timer
```

### Change Report Recipients

Edit `/opt/zaptec-report/appsettings.json`:

```json
"Email": {
  "ToEmails": ["new-recipient@example.com"],
  "CcEmails": ["cc@example.com"],
  "BccEmails": ["bcc@example.com"]
}
```

No restart needed, changes take effect on next run.

### Customize Email Template

The email body is generated in `EmailService.GenerateReportEmailBody()`. To customize:
1. Edit the source code
2. Rebuild and republish
3. Follow the update procedure above

## Monitoring and Notifications

### Setup Failed Run Alerts

Create `/etc/systemd/system/zaptec-report-failed@.service`:

```ini
[Unit]
Description=Alert on Zaptec Report Failure

[Service]
Type=oneshot
ExecStart=/usr/bin/systemd-cat -t zaptec-alert echo "Zaptec report failed on %H"
```

Add to `zaptec-report.service`:
```ini
[Unit]
OnFailure=zaptec-report-failed@%n.service
```

### Log Rotation

Systemd journal handles rotation automatically. To configure:

```bash
# Edit journald config
nano /etc/systemd/journald.conf

# Set max size
SystemMaxUse=500M
```

## Backup and Restore

### Backup Configuration

```bash
# Create backup directory
mkdir -p /root/zaptec-backup

# Backup configuration
cp /opt/zaptec-report/appsettings.json /root/zaptec-backup/
cp /opt/zaptec-report/template.xlsx /root/zaptec-backup/
cp /etc/systemd/system/zaptec-report.* /root/zaptec-backup/

# Backup credentials (sensitive!)
systemctl show zaptec-report.service | grep Environment > /root/zaptec-backup/env.txt
chmod 600 /root/zaptec-backup/env.txt
```

### Restore Configuration

```bash
cp /root/zaptec-backup/appsettings.json /opt/zaptec-report/
cp /root/zaptec-backup/template.xlsx /opt/zaptec-report/
cp /root/zaptec-backup/zaptec-report.* /etc/systemd/system/

systemctl daemon-reload
systemctl restart zaptec-report.timer
```

## Support

For issues with:
- **Zaptec API**: https://docs.zaptec.com
- **Application bugs**: Check the GitHub repository
- **Deployment issues**: Review logs with `journalctl -u zaptec-report.service`

## Web UI

The `--web` mode starts a persistent web server that lets you browse, filter, and export sessions interactively.

### Enable the Web UI Service

`deploy.sh` does not install or enable this unit — do that once by hand. It does
stop and restart it around a binary replacement, so updates need no manual step:

```bash
# Copy the service file (only if it is not installed yet - see the warning below)
cp /tmp/ZaptecUsageReport/systemd/zaptec-report-web.service /etc/systemd/system/
chmod 600 /etc/systemd/system/zaptec-report-web.service

# Reload and enable
systemctl daemon-reload
systemctl enable --now zaptec-report-web.service

# Check status
systemctl status zaptec-report-web.service
```

> **Warning:** If `/etc/systemd/system/zaptec-report-web.service` already exists,
> that `cp` destroys any `Environment=` credentials in it. Back it up and merge
> by hand instead:
>
> ```bash
> cp -p /etc/systemd/system/zaptec-report-web.service /root/zaptec-report-web.service.bak
> grep '^Environment=' /root/zaptec-report-web.service.bak
> ```
>
> Then re-add those lines under `[Service]` in the new unit.

### Access the UI

Open `http://<container-ip>:5080` in a browser.

### Configuration

The default port is `5080`. To change it, set the environment variable in the service file or edit `appsettings.json`:

```json
"Web": {
  "Port": "5080"
}
```

Or override per-instance in `/etc/systemd/system/zaptec-report-web.service`:

```ini
Environment="Web__Port=8080"
```

### View Web UI Logs

```bash
journalctl -u zaptec-report-web.service -f
```

---

## Summary Checklist

- [ ] LXC container created and running
- [ ] Application deployed via `deploy.sh`
- [ ] `appsettings.json` configured
- [ ] Credentials set in systemd service
- [ ] `template.xlsx` uploaded and accessible
- [ ] Manual test successful (`systemctl start zaptec-report.service`)
- [ ] Email received successfully
- [ ] Timer enabled (`systemctl enable zaptec-report.timer`)
- [ ] Timer running (`systemctl status zaptec-report.timer`)
- [ ] Next run scheduled (`systemctl list-timers`)
- [ ] Logs accessible (`journalctl -u zaptec-report.service`)
- [ ] (Optional) Web UI service enabled (`systemctl enable --now zaptec-report-web.service`)
- [ ] (Optional) Web UI accessible at `http://<container-ip>:5080`