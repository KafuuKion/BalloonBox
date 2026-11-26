"""Select the light preview for the measured user session; preserve the original V5 asset bookmarks."""
import json
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:3])
document = json.loads(source.read_bytes())
assert document['version'] == 5 and document['photography']['depthEdits']
for configuration in (document['photography'], document['checkpoint']['photoConfiguration']):
    configuration['isPhotorealistic'] = False
target.write_text(json.dumps(document, sort_keys=True, indent=2, ensure_ascii=False) + '\n')
