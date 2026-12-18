#!/usr/bin/python3
"""Keep the original local speaker command available for existing pipelines."""

from adapters.say.speak import main


if __name__ == "__main__":
    raise SystemExit(main())
