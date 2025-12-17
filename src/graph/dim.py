from dataclasses import dataclass


@dataclass
class IndexVar:
    name: str

    def __str__(self):
        return self.name

    def __repr__(self):
        return self.name

    def __eq__(self, other):
        if isinstance(other, IndexVar):
            return self.name == other.name
        return False

    def __hash__(self):
        return hash(self.name)
