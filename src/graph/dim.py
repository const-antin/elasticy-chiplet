from dataclasses import dataclass


@dataclass
class IndexVar:
    name: str

    def __str__(self):
        return self.name

    def __repr__(self):
        return self.name
