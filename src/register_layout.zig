const std = @import("std");
const assert = std.debug.assert;
const ReadRegistersRequest = @import("m_modbus").ReadRegistersRequest;
const types = @import("types.zig");

/// Register spacing between repeated primary measurement channel blocks.
const pmc_stride: u16 = 64;
/// Register spacing between repeated secondary measurement channel blocks.
const smc_stride: u16 = 32;

/// Read-register request for the probe's available measurement channel bitset.
pub const available_channels: ReadRegistersRequest = .{
    .address = 2047,
    .quantity = 2,
};

/// Read-register request for the probe operator-level register block.
pub const operator_level: ReadRegistersRequest = .{
    .address = 4287,
    .quantity = 4,
};

/// Read-register request used to identify a responding probe during scans.
pub const serial_number: ReadRegistersRequest = .{
    .address = 1335,
    .quantity = 8,
};

/// Builds a read-register request for an indexed repeated register block.
///
/// Caller:
/// - Must pass a positive register quantity.
/// - Must pass a stride at least as large as the register quantity.
/// - Must pass an index that fits the target register family.
///
/// Effects:
/// - Computes `base + stride * index` as the request address.
/// - Returns a read-register request with the requested quantity.
///
/// Failure:
/// - Triggers an assertion failure when quantity or stride is invalid.
fn request_for_index(
    base: u16,
    stride: u16,
    quantity: u16,
    index: anytype,
) ReadRegistersRequest {
    assert(quantity > 0);
    assert(stride >= quantity);

    return .{
        .address = base + (stride * @as(u16, index)),
        .quantity = quantity,
    };
}

/// Returns the read-register request for one sensor-identification field.
///
/// Caller:
/// - Must pass a valid `SensorIdentification` field enum value.
///
/// Effects:
/// - Maps the selected sensor-identification field to its Hamilton ARC register address.
/// - Returns an eight-register read request for the field.
///
/// Failure:
/// - Does not return errors.
pub fn sensor_identification_field(
    field: std.meta.FieldEnum(types.SensorIdentification),
) ReadRegistersRequest {
    const address: u16 = switch (field) {
        .sensor_ref => 1279,
        .sensor_name => 1287,
        .sensor_lot => 1295,
        .sensor_lot_date => 1303,
        .sensor_sn => 1311,
        .manufacturer_part_1 => 1319,
        .manufacturer_part_2 => 1327,
        .sensor_type => 1335,
        .power_supply => 1343,
        .pressure_range => 1351,
        .sensor_id => 1359,
        .a_length => 1367,
        .electrical_connection => 1383,
        .process_connection => 1391,
        .sensing_material => 1399,
    };

    return .{ .address = address, .quantity = 8 };
}

/// Returns the read-register request for one primary-channel description.
///
/// Caller:
/// - Must pass a primary channel index below six.
///
/// Effects:
/// - Computes the description register address from the primary channel index.
/// - Returns an eight-register read request for the channel description.
///
/// Failure:
/// - Triggers an assertion failure when the primary channel index is invalid.
pub fn pmc_description(index: u3) ReadRegistersRequest {
    assert(index < 6);

    return request_for_index(2079, pmc_stride, 8, index);
}

/// Returns the read-register request for one primary channel's available units.
///
/// Caller:
/// - Must pass a primary channel index below six.
///
/// Effects:
/// - Computes the available-units register address from the primary channel index.
/// - Returns a two-register read request for the channel unit bitset.
///
/// Failure:
/// - Triggers an assertion failure when the primary channel index is invalid.
pub fn pmc_available_physical_units(index: u3) ReadRegistersRequest {
    assert(index < 6);

    return request_for_index(2087, pmc_stride, 2, index);
}

/// Returns the read-register request for one primary-channel measurement.
///
/// Caller:
/// - Must pass a primary channel index below six.
///
/// Effects:
/// - Computes the measurement register address from the primary channel index.
/// - Returns a ten-register read request for the channel measurement.
///
/// Failure:
/// - Triggers an assertion failure when the primary channel index is invalid.
pub fn pmc_measurement(index: u3) ReadRegistersRequest {
    assert(index < 6);

    return request_for_index(2089, pmc_stride, 10, index);
}

/// Returns the read-register request for one secondary-channel description.
///
/// Caller:
/// - Must pass a secondary channel index.
///
/// Effects:
/// - Computes the description register address from the secondary channel index.
/// - Returns an eight-register read request for the channel description.
///
/// Failure:
/// - Does not return errors.
pub fn smc_description(index: u4) ReadRegistersRequest {
    return request_for_index(2463, smc_stride, 8, index);
}

/// Returns the read-register request for one secondary-channel measurement.
///
/// Caller:
/// - Must pass a secondary channel index.
///
/// Effects:
/// - Computes the measurement register address from the secondary channel index.
/// - Returns a six-register read request for the channel measurement.
///
/// Failure:
/// - Does not return errors.
pub fn smc_measurement(index: u4) ReadRegistersRequest {
    return request_for_index(2471, smc_stride, 6, index);
}
