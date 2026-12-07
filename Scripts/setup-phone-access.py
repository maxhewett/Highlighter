#!/usr/bin/env python3
"""Provision an opt-in Highlighter listener for one private IPv4 address."""
import argparse
import ipaddress
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import subprocess
import tempfile
import uuid

PRIVATE_LANS = [ipaddress.ip_network(block) for block in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]


def write_config(path, config):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as file:
        staging = Path(file.name)
        try:
            json.dump(config, file, indent=2)
            file.write("\n")
            file.flush()
            os.fsync(file.fileno())
            staging.replace(path)
        finally:
            if staging.exists():
                staging.unlink()


def openssl(*arguments):
    result = subprocess.run(["/usr/bin/openssl", *map(str, arguments)], capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "OpenSSL failed")


def provision(directory, address, hostname):
    label = f"Highlighter Phone Access {address}"
    ca_certificate = directory / "Highlighter-Phone-Root.pem"
    certificate = directory / "server.pem"
    key = directory / "server-key.pem"
    with tempfile.TemporaryDirectory(dir=directory) as scratch_path:
        scratch = Path(scratch_path)
        ca_key = scratch / "root.key"
        request = scratch / "server.csr"
        root_settings = scratch / "root.cnf"
        root_settings.write_text(f"""[req]
distinguished_name = dn
prompt = no
x509_extensions = ca
[dn]
CN = {label}
[ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
""")
        leaf_settings = scratch / "server.cnf"
        names = f"IP:{address}" + (f",DNS:{hostname}" if hostname else "")
        leaf_settings.write_text(f"""basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = {names}
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
""")
        openssl("req", "-new", "-x509", "-nodes", "-newkey", "rsa:2048", "-sha256",
                "-days", "365", "-config", root_settings, "-keyout", ca_key, "-out", ca_certificate)
        openssl("req", "-new", "-nodes", "-newkey", "rsa:2048", "-sha256", "-subj", f"/CN={address}",
                "-keyout", key, "-out", request)
        openssl("x509", "-req", "-in", request, "-CA", ca_certificate, "-CAkey", ca_key,
                "-set_serial", f"0x{secrets.token_hex(16)}", "-days", "90", "-sha256",
                "-extfile", leaf_settings, "-out", certificate)
        openssl("verify", "-purpose", "sslserver", "-CAfile", ca_certificate, certificate)
        der = scratch / "root.cer"
        openssl("x509", "-in", ca_certificate, "-outform", "DER", "-out", der)
        profile_path = directory / "Highlighter-Phone-Setup.mobileconfig"
        profile_id = f"local.highlighter.phone.{uuid.uuid4()}"
        profile = {
            "PayloadDisplayName": label, "PayloadDescription": "Trust the HTTPS certificate for this Highlighter Mac.",
            "PayloadIdentifier": profile_id, "PayloadType": "Configuration", "PayloadVersion": 1,
            "PayloadUUID": str(uuid.uuid4()).upper(),
            "PayloadContent": [{
                "PayloadCertificateFileName": "Highlighter-Phone-Root.cer", "PayloadContent": der.read_bytes(),
                "PayloadDisplayName": label, "PayloadIdentifier": profile_id + ".certificate",
                "PayloadType": "com.apple.security.root", "PayloadUUID": str(uuid.uuid4()).upper(), "PayloadVersion": 1,
            }],
        }
        profile_path.write_bytes(plistlib.dumps(profile))
    password_file = directory / "access-code"
    password_file.write_text(secrets.token_urlsafe(24) + "\n")
    key.chmod(0o600)
    password_file.chmod(0o600)
    return certificate, key, password_file, profile_path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", type=Path, default=Path("Configuration/local.json"))
    parser.add_argument("--address", type=ipaddress.IPv4Address, help="Mac's private IPv4 address on the Wi-Fi network")
    parser.add_argument("--port", type=int, default=8798)
    parser.add_argument("--hostname", help="DNS name clients will use for passkeys, such as the Mac’s .local hostname")
    parser.add_argument("--require-authentication", action=argparse.BooleanOptionalAction, default=None,
                        help="Require an access code and HTTPS. Defaults to off on new setups.")
    action = parser.add_mutually_exclusive_group()
    action.add_argument("--renew", action="store_true", help="Replace the certificate and access code")
    action.add_argument("--disable", action="store_true")
    args = parser.parse_args()

    config_path = args.config.resolve(strict=True)
    config = json.loads(config_path.read_text())
    previous = config.get("phoneAccess")
    if args.disable:
        config.pop("phoneAccess", None)
        write_config(config_path, config)
        print("Phone access disabled in configuration. Restart Highlighter.")
        return
    if not args.address or not any(args.address in network for network in PRIVATE_LANS):
        parser.error("Use --address with the Mac's private IPv4 address.")
    if not 1024 <= args.port <= 65535 or args.port == config.get("port", 8797):
        parser.error("Choose a separate phone port from 1024 to 65535.")
    if previous and not args.renew:
        parser.error("Phone access is already configured. Use --renew to replace it or --disable to turn it off.")
    hostname = (args.hostname or (previous or {}).get("passkeyHost") or "").lower()
    labels = hostname.split(".")
    if hostname and (len(hostname) > 253 or len(labels) < 2 or not re.search(r"[a-z]", labels[-1]) or
                     not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part) for part in labels)):
        parser.error("Use a DNS hostname with at least two labels for --hostname.")

    os.umask(0o077)
    require_authentication = args.require_authentication
    if require_authentication is None:
        require_authentication = (previous or {}).get("requireAuthentication", False)
    root = Path(config.get("storagePath", "./var")).resolve() / "phone-access"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="setup-", dir=root))
    try:
        certificate, key, password, profile = provision(directory, args.address, hostname)
        config["phoneAccess"] = {
            "address": str(args.address), "port": args.port, "certificatePath": str(certificate),
            "privateKeyPath": str(key), "passwordPath": str(password), "trustProfilePath": str(profile),
            "requireAuthentication": require_authentication,
        }
        if hostname:
            config["phoneAccess"]["passkeyHost"] = hostname
        write_config(config_path, config)
    except BaseException:
        shutil.rmtree(directory)
        raise
    scheme = "https" if require_authentication else "http"
    print(f"Phone URL: {scheme}://{args.address}:{args.port}")
    if hostname:
        print(f"Passkey URL after enabling HTTPS: https://{hostname}:{args.port}")
    if require_authentication:
        print(f"AirDrop this profile to your iPhone: {profile}")
        print("Use Network Access in the menu bar to copy the access code after restart.")
    print("Restart Highlighter to apply the phone settings.")


if __name__ == "__main__":
    main()
