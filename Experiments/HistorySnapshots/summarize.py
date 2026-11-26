"""Summarize three matched, fresh processes. Keep the per-action measurements in receipt.json."""
import argparse
import hashlib
import json
import platform
import subprocess
import math
import statistics
from pathlib import Path


def timings(values):
    values = sorted(values)
    return {
        'median_ms': statistics.median(values),
        'p95_ms': values[math.ceil(0.95 * len(values)) - 1],
        'max_ms': values[-1],
    }


def read(run_dir):
    result = {}
    for policy in ('none', 'shared', 'encoded'):
        receipt = json.loads((run_dir / policy / 'receipt.json').read_text())
        steps = receipt['steps']
        assert len(steps) == receipt['actionCount'] == 50
        growth = receipt['retained']['rss'] - receipt['baseline']['rss']
        result[policy] = {
            'pid': receipt['pid'],
            'input_scene_sha256': receipt['inputSHA256'],
            'collision_fixture_sha256': receipt['platformSHA256'],
            'initial_file_bytes': receipt['initialFileBytes'],
            'final_file_bytes': receipt['finalFileBytes'],
            'physics': {
                'initial_membrane_step': receipt['initialPhysicsSteps'],
                'final_membrane_step': steps[-1]['membraneStep'],
                'final_spring_step': steps[-1].get('springStep'),
                'initial_measured_contact_witness_fraction': receipt['collisionWitnessFraction'],
                'initial_measured_contact_penetration_m': receipt['collisionPenetration'],
                'initial_measured_rms_deformation_m': receipt['initialRMS'],
                'scene_objects_excluding_avatar': receipt['objectCount'],
                'original_oriented_depth_raster': receipt['depthSize'],
                'final_depth_edit_runs': receipt['lastDepthRuns'],
            },
            'local_depth_undo_after_global_jumps_matched': receipt.get('restoredDepthUndoMatched'),
            'start_rss': receipt['baseline']['rss'],
            'retained_rss': receipt['retained']['rss'],
            'rss_growth': growth,
            'start_footprint': receipt['baseline']['physicalFootprint'],
            'retained_footprint': receipt['retained']['physicalFootprint'],
            'footprint_growth': receipt['retained']['physicalFootprint'] - receipt['baseline']['physicalFootprint'],
            'after_each_five_edits': [
                {'edit': s['index'], 'rss': s['memory']['rss'], 'physical_footprint': s['memory']['physicalFootprint']}
                for s in steps if s['index'] % 5 == 0
            ],
            'footprint_growth_from_edit_5_to_50': steps[49]['memory']['physicalFootprint'] - steps[4]['memory']['physicalFootprint'],
            'process_peak_through_capture': receipt['retained']['lifetimePeakRSS'],
            'process_peak_including_replay': receipt['final']['lifetimePeakRSS'],
            'fifty_end_states_json_bytes': sum(step['afterBytes'] for step in steps),
            'hundred_endpoints_json_bytes': sum(step['beforeBytes'] + step['afterBytes'] for step in steps),
            'retained_encoded_bytes': receipt['retainedEncodedBytes'],
            'before_states_matching_previous_end': sum(step['previousBoundaryIdentical'] for step in steps),
            'before_after_shared_membrane_buffers': sum(step['membranePointsShareStorage'] for step in steps),
            'jumps': receipt['jumps'],
            'displayable_frame': receipt.get('displayableFrame'),
            'edit': timings([step['editMS'] for step in steps]),
            'disk_format_encoding': timings([step['encodeAfterMS'] for step in steps]),
            'replay_ms': receipt['replayMS'],
            'replay_matched': receipt['replayMatched'],
            'all_jumps_matched': all(row['matched'] for row in receipt['jumps']) if receipt['jumps'] else None,
        }
    assert len({r['pid'] for r in result.values()}) == 3
    for row in result.values():
        row['footprint_growth_minus_no_retention'] = row['footprint_growth'] - result['none']['footprint_growth']
        row['growth_minus_no_retention'] = row['rss_growth'] - result['none']['rss_growth']
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('output', type=Path)
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--original-v5', type=Path)
    parser.add_argument('--hardware-json', type=Path)
    parser.add_argument('--full-frame-observation', type=Path)
    parser.add_argument('--configuration', default='unspecified')
    parser.add_argument('--archive', type=Path)
    args = parser.parse_args()
    root = args.output
    models = subprocess.run(['/usr/sbin/sysctl', '-n', 'machdep.cpu.brand_string'], text=True, capture_output=True)
    report = {
        'environment': {
            'machine': platform.machine(), 'os': platform.mac_ver()[0],
            'processor': models.stdout.strip() or None, 'build': args.configuration,
            'binary_sha256': hashlib.sha256(args.binary.read_bytes()).hexdigest() if args.binary else None,
        },
        'definitions': {
            'workload': 'One V5 iPhone photo with corrected depth, posed Twist VRM and VRMA, two additional balloons and a USDZ contact tool. Ten cycles of one six-sample tool drag with six solver steps, one orbit, one HDR toggle, one depth stroke and one motion time edit.',
            'none': 'Capture, encode, hash and discard both endpoints in the same workload. Keep small validation receipts.',
            'shared': 'Product action timeline retains the before and after live state, including decoded resources. Common audit captures and encoding match the other policies.',
            'encoded': 'Retain separately encoded project-file JSON for both ends of every action. Navigation decodes and reopens the original assets.',
            'bytes': 'Integer bytes. File encoding uses the same sorted, pretty-printed JSON as V5 disk writes. Current RSS is Darwin proc_pidinfo. Process peak is getrusage.ru_maxrss. Footprint is TASK_VM_INFO.phys_footprint.',
            'retained': 'Immediately after all 50 actions, before jumping, undoing the last depth stroke or constructing the replay workspace.',
            'jump_ms': 'Wall-clock time inside the navigation call through restoring actual physics, photography and panels, before audit encoding. Excludes screen painting. Shared is the product implementation, encoded is a disk-format comparison.',
            'displayable_frame': 'One actual jump to state 50 immediately followed by the current PhotoPreviewView composite and HDR/SDR CGImage selection, using the same sizing as the product. Excludes window presentation and display scanout.',
            'replay_ms': 'One actual simulation of all 50 user edits from a separately reopened baseline, excluding initial asset loading, capture and validation.',
            'matching': 'Normalized V5 SHA-256 covers all configuration, objects, solver state, avatar and corrected photo data. Effective pause is retained in each jump receipt. Local depth undo after global history navigation is verified separately.',
            'scene_setup': 'preview_fixture.py selects light preview in the two saved photo mode fields. The V5 scene originally opens in full-resolution photorealistic mode. The source photo, its edits, avatar, pose, animation, lighting, HDR setting and resource bookmarks are identical.',
            'storage_sharing': 'Count of actions with identical membrane-point backing addresses before and after while both Swift Array buffers are alive. Duplicate logical boundaries compare full normalized V5 values.',
        },
        'original_v5_sha256': hashlib.sha256(args.original_v5.read_bytes()).hexdigest() if args.original_v5 else None,
        'run_environment': json.loads((root / 'run-environment.json').read_text()) if (root / 'run-environment.json').exists() else None,
        'modes': read(root),
    }
    if args.hardware_json:
        report['environment'].update(json.loads(args.hardware_json.read_text()))
    if args.full_frame_observation:
        report['separate_full_resolution_preflight'] = json.loads(args.full_frame_observation.read_text())
    content = json.dumps(report, indent=2, ensure_ascii=False) + '\n'
    (root / 'summary.json').write_text(content)
    if args.archive:
        args.archive.write_text(content)
    print(content, end='')
