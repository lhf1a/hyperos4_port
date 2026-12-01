"""Generate the classic A2DP software-encoding policy from the Flyme SKU policy."""
import sys
from pathlib import Path
from xml.etree import ElementTree as ET

def main(sku, template, destination):
    ET.register_namespace("xi", "http://www.w3.org/2001/XInclude")
    tree = ET.parse(sku)
    modules = tree.find("modules")
    pcm = ET.parse(template).getroot()
    pcm.set("name", "bluetooth")
    tags = {port.get("tagName") for port in pcm.findall("devicePorts/devicePort")
            if port.get("type", "").startswith("AUDIO_DEVICE_OUT_BLUETOOTH_A2DP")}
    if len(tags) != 3 or modules is None or modules.find("module[@name='bluetooth']") is not None:
        raise ValueError("Unexpected Bluetooth modules or A2DP ports")
    for module_name in ("primary", "bluetooth_qti"):
        module = modules.find(f"module[@name='{module_name}']")
        outputs = module.find("devicePorts")
        routes = module.find("routes")
        matched = [port for port in outputs if port.get("tagName") in tags]
        if len(matched) != len(tags):
            raise ValueError(f"Missing A2DP outputs on {module_name}")
        for port in matched:
            outputs.remove(port)
        for route in list(routes):
            if route.get("sink") in tags:
                routes.remove(route)
        if module_name == "bluetooth_qti":
            mixes = module.find("mixPorts")
            mixes.remove(mixes.find("mixPort[@name='a2dp_lhdc output']"))
    for group, key, keep in (("devicePorts","tagName",tags),("routes","sink",tags),
                              ("mixPorts","name",{"a2dp output"})):
        for child in list(pcm.find(group)):
            if child.get(key) not in keep:
                pcm.find(group).remove(child)
    modules.append(pcm)
    tree.write(destination, encoding="utf-8", xml_declaration=True)

if __name__ == "__main__":
    main(*(Path(arg) for arg in sys.argv[1:]))
