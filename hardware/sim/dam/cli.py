#!/usr/bin/env python3
"""Build reusable chiplet models or run an independently configured DAM fabric."""
import argparse
import json
from pathlib import Path
import backend


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    build = sub.add_parser('build', help='build every node model a fabric needs')
    build.add_argument('--grid-n', type=int, default=1, help='local motif size per node')
    build.add_argument('--grid-x', type=int, default=1, help='DAM node columns')
    build.add_argument('--grid-y', type=int, default=1, help='DAM node rows')
    build.add_argument('--chiplet', action='store_true',
                       help='separate chiplets, each with its own IO ring (default: one chip)')
    build.add_argument('--design', help='design name or path, overriding the grid options')
    build.add_argument('--opt-level', type=int, choices=range(4), default=2)
    build.add_argument('--scalar-bits', type=int, choices=(1, 4), default=1)
    build.add_argument('--link-mode', choices=('ordinary', 'symbolic'), default='ordinary')
    build.add_argument('--transport-mode', choices=('legacy', 'hybrid'), default='legacy')
    run = sub.add_parser('run')
    run.add_argument('config', type=Path)
    run.add_argument('--timeout-secs', type=float, default=600)
    run.add_argument('--log', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    if args.command == 'build':
        # A design's nodes are not all the same shape, so a fabric needs one
        # model per node class, not one model.
        design, design_path = backend.design_modules().resolve(
            grid_n=args.grid_n, grid_x=args.grid_x, grid_y=args.grid_y,
            chiplet=args.chiplet, name=args.design)
        models = {key: str(backend.ensure_model(
                      root, args.grid_n, args.opt_level, args.scalar_bits, args.link_mode,
                      design_path=design_path, node_class=key,
                      transport_mode=args.transport_mode, grid_x=design.grid_x,
                      grid_y=design.grid_y) / 'node')
                  for key in design.node_classes()}
        driver = backend.ensure_driver(root)
        print(json.dumps({'design': design.name, 'design_file': str(design_path),
                          'mode': design.mode, 'transport_mode': args.transport_mode,
                          'grid_x': design.grid_x, 'grid_y': design.grid_y,
                          'models': models, 'driver': str(driver)},
                         indent=2))
    else:
        success, log = backend.run_config(args.config, timeout_secs=args.timeout_secs,
                                          log_path=args.log, elasticy_root=root)
        print(f'Log: {log}')
        raise SystemExit(0 if success else 1)


if __name__ == '__main__':
    main()
