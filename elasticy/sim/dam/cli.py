#!/usr/bin/env python3
"""Build reusable chiplet models or run an independently configured DAM fabric."""
import argparse
import json
from pathlib import Path
import backend


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    build = sub.add_parser('build')
    build.add_argument('--grid-n', type=int, default=1)
    build.add_argument('--opt-level', type=int, choices=range(4), default=2)
    build.add_argument('--scalar-bits', type=int, choices=(1, 4), default=1)
    build.add_argument('--link-mode', choices=('ordinary', 'symbolic'), default='ordinary')
    build.add_argument('--transport-mode', choices=('legacy', 'hybrid'), default='legacy')
    build.add_argument('--grid-x', type=int, default=2)
    build.add_argument('--grid-y', type=int, default=2)
    run = sub.add_parser('run')
    run.add_argument('config', type=Path)
    run.add_argument('--timeout-secs', type=float, default=600)
    run.add_argument('--log', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    if args.command == 'build':
        model = backend.ensure_model(root, args.grid_n, args.opt_level, args.scalar_bits,
                                     args.link_mode, transport_mode=args.transport_mode,
                                     grid_x=args.grid_x, grid_y=args.grid_y)
        driver = backend.ensure_driver(root)
        print(json.dumps({'model': str(model / 'node'), 'driver': str(driver)}))
    else:
        success, log = backend.run_config(args.config, timeout_secs=args.timeout_secs,
                                          log_path=args.log, elasticy_root=root)
        print(f'Log: {log}')
        raise SystemExit(0 if success else 1)


if __name__ == '__main__':
    main()
