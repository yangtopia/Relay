"""Package the tested bundle for Xcode Organizer. No credentials are embedded."""
from datetime import datetime, timezone
from pathlib import Path
import argparse
import plistlib
import subprocess
import tempfile

options = argparse.ArgumentParser()
options.add_argument("variant", choices=["store", "direct"])
options.add_argument("--team", required=True)
args = options.parse_args()
root = Path(__file__).resolve().parents[1]
release = root / "build/release"
app = Path((release / (args.variant + ".path")).read_text().strip())
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)],check=True)
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
stage = Path(tempfile.mkdtemp(prefix="export-",dir=release))
archive = stage / "Relay.xcarchive"
products = archive / "Products/Applications"
products.mkdir(parents=True)
subprocess.run(["ditto", str(app),str(products / app.name)],check=True)
properties = {k:info[k] for k in ("CFBundleIdentifier","CFBundleShortVersionString","CFBundleVersion")}
properties.update(ApplicationPath="Applications/Relay.app", Architectures=["arm64"], Team=args.team, IconPaths=["Applications/Relay.app/Contents/Resources/Relay.icns"])
metadata = dict(ArchiveVersion=2, CreationDate=datetime.now(timezone.utc).replace(tzinfo=None), Name="Relay", SchemeName="Relay", ApplicationProperties=properties)
(archive / "Info.plist").write_bytes(plistlib.dumps(metadata))
for destination in ["export","upload"]:
    export = dict(method="app-store-connect" if args.variant=="store" else "developer-id",
                  destination=destination,teamID=args.team,signingStyle="automatic",
                  manageAppVersionAndBuildNumber=False,uploadSymbols=False)
    if args.variant == "direct":
        export.update(signingStyle="manual", signingCertificate="Developer ID Application")
    (stage / (destination + ".plist")).write_bytes(plistlib.dumps(export))
(release / (args.variant + "-archive.path")).write_text(str(stage) + "\n")
print(stage)
