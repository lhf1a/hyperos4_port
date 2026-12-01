-- Release incoming SMS on slot 1 instead of queuing it during boot power optimization.
UPDATE qcril_properties_table SET value='0' WHERE property='persist.vendor.radio.poweron_opt';
UPDATE qcril_properties_table SET def_val='13.0', value=NULL WHERE property='qcrildb_version';
